import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/models/connection_profile.dart';
import 'package:telemux/providers/active_connection_provider.dart';
import 'package:telemux/providers/active_terminal_supervisor_provider.dart';
import 'package:telemux/providers/connection_profiles_provider.dart';
import 'package:telemux/providers/credential_enrollment_provider.dart';
import 'package:telemux/providers/credential_invalidation_provider.dart';
import 'package:telemux/screens/settings/terminal_settings_screen.dart';
import 'package:telemux/screens/terminal/tmux_workspace_screen.dart';
import 'package:telemux/services/connections/connection_profile_validator.dart';
import 'package:telemux/services/security/host_key_trust_repository.dart';
import 'package:telemux/services/security/host_key_trust_store.dart';
import 'package:telemux/widgets/app_version_label.dart';
import 'package:telemux/widgets/connections/credential_encryption_note.dart';
import 'package:telemux/widgets/connections/credentials_invalidated_banner.dart';
import 'package:telemux/widgets/connections/delete_connection_confirmation_dialog.dart';
import 'package:telemux/widgets/ssh/host_key_approval_sheet.dart';

typedef ConnectionProfilesConnectionHandler = Future<bool> Function(
  BuildContext context,
  WidgetRef ref,
  ActiveConnectionState connection,
);

class ConnectionProfilesScreen extends ConsumerWidget {
  const ConnectionProfilesScreen({this.onConnected, super.key});

  final ConnectionProfilesConnectionHandler? onConnected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AsyncValue<List<ConnectionProfile>> profiles = ref.watch(
      connectionProfilesProvider,
    );
    final bool credentialsInvalidated = ref
            .watch(credentialInvalidationProvider)
            .asData
            ?.value
            .noticeActive ??
        false;

    _openWorkspaceOnConnect(context, ref);

    return Scaffold(
      appBar: AppBar(
        title: const Text('TeleMux'),
        actions: <Widget>[
          IconButton(
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (BuildContext context) {
                    return const TerminalSettingsScreen();
                  },
                ),
              );
            },
            icon: const Icon(Icons.settings_outlined),
            tooltip: 'Terminal settings',
          ),
          IconButton(
            onPressed: () {
              _showConnectionProfileForm(context);
            },
            icon: const Icon(Icons.add_link_outlined),
            tooltip: 'Add SSH connection',
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: <Widget>[
            if (credentialsInvalidated) const CredentialsInvalidatedBanner(),
            Expanded(
              child: profiles.when(
                data: (List<ConnectionProfile> items) {
                  return _ConnectionProfileList(profiles: items);
                },
                error: (Object error, StackTrace stackTrace) {
                  return const Center(child: Text('Profiles unavailable'));
                },
                loading: () {
                  return const Center(child: CircularProgressIndicator());
                },
              ),
            ),
            const AppVersionLabel(),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () {
          _showConnectionProfileForm(context);
        },
        icon: const Icon(Icons.add_outlined),
        label: const Text('Add connection'),
      ),
    );
  }

  // Navigates straight into the workspace on the edge into `connected`, so a
  // successful connect (including the reconnect that runs after host-key
  // approval, which has no BuildContext of its own) opens the workspace without
  // a second manual tap. Listening at the screen level keeps a single, stable
  // listener and never fires for the initial value.
  void _openWorkspaceOnConnect(BuildContext context, WidgetRef ref) {
    ref.listen<ActiveConnectionState>(
      activeConnectionProvider,
      (ActiveConnectionState? previous, ActiveConnectionState next) {
        final HostKeyApprovalRequest? approval = next.hostKeyApproval;
        if (next.status == ActiveConnectionStatus.hostKeyNeedsApproval &&
            approval != null) {
          unawaited(_showHostKeyApproval(context, ref, approval));
          return;
        }
        final bool justConnected =
            previous?.status != ActiveConnectionStatus.connected &&
                next.status == ActiveConnectionStatus.connected;
        if (!justConnected) {
          return;
        }

        unawaited(_handleConnected(context, ref, next));
      },
    );
  }

  Future<void> _handleConnected(
    BuildContext context,
    WidgetRef ref,
    ActiveConnectionState connection,
  ) async {
    final ConnectionProfilesConnectionHandler? handler = onConnected;
    if (handler != null && await handler(context, ref, connection)) {
      return;
    }
    if (!context.mounted) {
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) {
          return const TmuxWorkspaceScreen();
        },
      ),
    );
  }

  Future<void> _showHostKeyApproval(
    BuildContext context,
    WidgetRef ref,
    HostKeyApprovalRequest request,
  ) {
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (BuildContext sheetContext) {
        return HostKeyApprovalSheet(
          request: request,
          onApprove: () {
            Navigator.of(sheetContext).pop();
            unawaited(
              ref
                  .read(activeConnectionProvider.notifier)
                  .approvePendingHostKey(request),
            );
          },
          onReject: () {
            Navigator.of(sheetContext).pop();
            ref.read(activeConnectionProvider.notifier).rejectPendingHostKey();
          },
        );
      },
    );
  }

  Future<void> _showConnectionProfileForm(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      enableDrag: false,
      isDismissible: false,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (BuildContext context) {
        return const _ConnectionProfileForm();
      },
    );
  }
}

class _ConnectionProfileList extends ConsumerWidget {
  const _ConnectionProfileList({required this.profiles});

  final List<ConnectionProfile> profiles;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (profiles.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('No saved connections'),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: profiles.length,
      separatorBuilder: (BuildContext context, int index) {
        return const SizedBox(height: 12);
      },
      itemBuilder: (BuildContext context, int index) {
        final ConnectionProfile profile = profiles[index];

        return _ConnectionProfileTile(profile: profile);
      },
    );
  }
}

class _ConnectionProfileTile extends ConsumerWidget {
  const _ConnectionProfileTile({required this.profile});

  final ConnectionProfile profile;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ThemeData theme = Theme.of(context);
    final ActiveConnectionState connection = ref.watch(
      activeConnectionProvider,
    );
    final bool isSelected = connection.selectedProfileId == profile.id;
    final bool isConnecting =
        isSelected && connection.status == ActiveConnectionStatus.connecting;
    final bool isConnected =
        isSelected && connection.status == ActiveConnectionStatus.connected;
    final bool needsHostKeyApproval = isSelected &&
        connection.status == ActiveConnectionStatus.hostKeyNeedsApproval &&
        connection.hostKeyApproval != null;

    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(color: theme.colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      // The actions sit on their own row rather than in `ListTile.trailing`:
      // the tile carries up to four of them (192dp), which a trailing slot
      // subtracts from the title/subtitle column. On phone widths that starves
      // the identity text down to a zero-width sliver — ListTile clamps the
      // text constraint instead of overflowing, so it degrades silently rather
      // than raising a RenderFlex error.
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          ListTile(
            leading: const Icon(Icons.dns_outlined),
            title: Text(profile.displayName),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('${profile.username}@${profile.host}:${profile.port}'),
                const SizedBox(height: 4),
                Text(_statusLabel(connection)),
              ],
            ),
            isThreeLine: true,
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8, bottom: 8),
            child: Align(
              alignment: Alignment.centerRight,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (needsHostKeyApproval)
                    IconButton(
                      onPressed: () {
                        _showHostKeyApproval(
                          context,
                          ref,
                          connection.hostKeyApproval!,
                        );
                      },
                      icon: const Icon(Icons.verified_user_outlined),
                      tooltip: 'Review host key',
                    )
                  else if (isConnected) ...<Widget>[
                    IconButton(
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (BuildContext context) {
                              return const TmuxWorkspaceScreen();
                            },
                          ),
                        );
                      },
                      icon: const Icon(Icons.account_tree_outlined),
                      tooltip: 'Open workspace',
                    ),
                    IconButton(
                      onPressed: () {
                        unawaited(_disconnect(ref));
                      },
                      icon: const Icon(Icons.link_off_outlined),
                      tooltip: 'Disconnect',
                    ),
                  ] else
                    IconButton(
                      onPressed: _canConnect && !isConnecting
                          ? () => _connect(ref)
                          : null,
                      icon: isConnecting
                          ? const SizedBox.square(
                              dimension: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.play_arrow_outlined),
                      tooltip: _canConnect ? 'Connect' : _credentialPendingLabel,
                    ),
                  IconButton(
                    onPressed: () {
                      unawaited(_forgetHostKey(context, ref));
                    },
                    icon: const Icon(Icons.key_off_outlined),
                    tooltip: 'Forget host key',
                  ),
                  IconButton(
                    onPressed: () {
                      unawaited(_confirmAndDelete(context, ref));
                    },
                    icon: const Icon(Icons.delete_outline),
                    tooltip: 'Delete connection',
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  bool get _canConnect {
    final String? credentialReference = profile.credentialReference;
    return credentialReference != null && credentialReference.trim().isNotEmpty;
  }

  String get _credentialPendingLabel {
    return switch (profile.authMethod) {
      ConnectionProfileAuthMethod.password => 'Credential setup pending',
      ConnectionProfileAuthMethod.privateKey => 'Private key setup pending',
    };
  }

  String _statusLabel(ActiveConnectionState connection) {
    final bool isSelected = connection.selectedProfileId == profile.id;

    if (!isSelected) {
      return _canConnect ? 'Ready' : _credentialPendingLabel;
    }

    return switch (connection.status) {
      ActiveConnectionStatus.disconnected =>
        _canConnect ? 'Ready' : _credentialPendingLabel,
      ActiveConnectionStatus.connecting => 'Connecting',
      ActiveConnectionStatus.hostKeyNeedsApproval =>
        'Host key approval required',
      ActiveConnectionStatus.connected => 'Connected',
      ActiveConnectionStatus.failed => _failureLabel(connection.failureKind),
    };
  }

  String _failureLabel(ActiveConnectionFailureKind? failureKind) {
    return switch (failureKind) {
      ActiveConnectionFailureKind.credentialSetupPending =>
        'Credential setup pending',
      ActiveConnectionFailureKind.credentialResolutionFailed =>
        'Credential unavailable',
      ActiveConnectionFailureKind.credentialUnlockRequired =>
        'Fingerprint required',
      ActiveConnectionFailureKind.credentialUnlockInvalidated =>
        'Fingerprint changed — saved credentials were cleared',
      ActiveConnectionFailureKind.credentialKeyMaterialInvalid =>
        'Invalid private key or wrong passphrase',
      ActiveConnectionFailureKind.hostKeyTrustUnavailable =>
        'Host key trust unavailable',
      ActiveConnectionFailureKind.hostKeyAcceptanceFailed =>
        'Host key trust failed',
      ActiveConnectionFailureKind.invalidOptions =>
        'Connection options invalid',
      ActiveConnectionFailureKind.targetRejected =>
        'Host not found — check the address',
      ActiveConnectionFailureKind.connectFailed => 'Connection failed',
      ActiveConnectionFailureKind.connectionRefused =>
        'Connection refused — check the host and SSH port',
      ActiveConnectionFailureKind.connectionUnreachable =>
        'Host unreachable — check the address and network',
      ActiveConnectionFailureKind.connectionTimedOut => 'Connection timed out',
      ActiveConnectionFailureKind.protocolMismatch => 'Not an SSH server',
      ActiveConnectionFailureKind.hostKeyRejected =>
        'Host key changed — connection blocked',
      ActiveConnectionFailureKind.authenticationFailed =>
        'Authentication failed — check your password or key',
      ActiveConnectionFailureKind.authenticationTimeout =>
        'Authentication timed out',
      ActiveConnectionFailureKind.unknown || null => 'Connection failed',
    };
  }

  Future<void> _connect(WidgetRef ref) async {
    final ActiveConnectionState activeConnection = ref.read(
      activeConnectionProvider,
    );
    if (activeConnection.selectedProfileId != null &&
        activeConnection.selectedProfileId != profile.id) {
      await ref
          .read(activeTerminalSupervisorProvider.notifier)
          .exit(ActiveTerminalSupervisorExitReason.profileReplacement);
    }
    await ref.read(activeConnectionProvider.notifier).connectProfile(profile);
  }

  Future<void> _disconnect(WidgetRef ref) async {
    await ref
        .read(activeTerminalSupervisorProvider.notifier)
        .exit(ActiveTerminalSupervisorExitReason.disconnect);
    await ref.read(activeConnectionProvider.notifier).disconnect();
  }

  Future<void> _showHostKeyApproval(
    BuildContext context,
    WidgetRef ref,
    HostKeyApprovalRequest request,
  ) {
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (BuildContext sheetContext) {
        return HostKeyApprovalSheet(
          request: request,
          onApprove: () {
            Navigator.of(sheetContext).pop();
            unawaited(
              ref
                  .read(activeConnectionProvider.notifier)
                  .approvePendingHostKey(request),
            );
          },
          onReject: () {
            Navigator.of(sheetContext).pop();
            ref.read(activeConnectionProvider.notifier).rejectPendingHostKey();
          },
        );
      },
    );
  }

  // Recovery path for a legitimate host-key rotation: trust is pinned by
  // fingerprint, so a rotated key is refused until the old pin is dropped, and
  // this is the only escape that does not also destroy stored credentials.
  Future<void> _forgetHostKey(BuildContext context, WidgetRef ref) async {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final HostKeyTrustRepository trustRepository = ref.read(
      hostKeyTrustRepositoryProvider,
    );

    final bool forgotten = await _forgetHostKeySafely(trustRepository, profile);
    if (!context.mounted) {
      return;
    }

    messenger.showSnackBar(
      SnackBar(
        content: Text(
          forgotten
              ? _hostKeyTrustClearedMessage
              : _hostKeyTrustUnavailableMessage,
        ),
      ),
    );
  }

  Future<void> _confirmAndDelete(BuildContext context, WidgetRef ref) async {
    final bool confirmed = await DeleteConnectionConfirmationDialog.show(
      context,
      connectionName: profile.displayName,
    );
    if (!confirmed) {
      return;
    }
    await _delete(ref);
  }

  Future<void> _delete(WidgetRef ref) async {
    final CredentialEnrollmentService credentialEnrollment = ref.read(
      credentialEnrollmentProvider,
    );
    final PrivateKeyCredentialEnrollmentService privateKeyEnrollment = ref.read(
      privateKeyCredentialEnrollmentProvider,
    );
    final ActiveConnectionState activeConnection = ref.read(
      activeConnectionProvider,
    );
    final ActiveConnectionController activeConnectionController = ref.read(
      activeConnectionProvider.notifier,
    );
    final ConnectionProfilesController profilesController = ref.read(
      connectionProfilesProvider.notifier,
    );
    final HostKeyTrustRepository trustRepository = ref.read(
      hostKeyTrustRepositoryProvider,
    );
    // Read the siblings up front: after the deletion this tile is gone and its
    // ref can no longer be used.
    final bool forgetHostKey = _isLastProfileForTarget(
      profile: profile,
      profiles: ref.read(connectionProfilesProvider).value ??
          const <ConnectionProfile>[],
    );

    if (activeConnection.selectedProfileId == profile.id) {
      await ref
          .read(activeTerminalSupervisorProvider.notifier)
          .exit(ActiveTerminalSupervisorExitReason.profileReplacement);
      await activeConnectionController.disconnect();
    }

    if (profile.authMethod == ConnectionProfileAuthMethod.password) {
      await _deletePasswordCredentialBestEffort(
        credentialEnrollment,
        profile.credentialReference,
      );
    } else {
      await _deletePrivateKeyCredentialBestEffort(
        privateKeyEnrollment,
        profile.credentialReference,
      );
    }

    await profilesController.deleteProfile(profile.id);

    if (forgetHostKey) {
      await _forgetHostKeySafely(trustRepository, profile);
    }
  }
}

class _ConnectionProfileForm extends ConsumerStatefulWidget {
  const _ConnectionProfileForm();

  @override
  ConsumerState<_ConnectionProfileForm> createState() {
    return _ConnectionProfileFormState();
  }
}

class _ConnectionProfileFormState
    extends ConsumerState<_ConnectionProfileForm> {
  final TextEditingController _displayNameController = TextEditingController();
  final TextEditingController _hostController = TextEditingController();
  final TextEditingController _portController =
      TextEditingController(text: '22');
  final TextEditingController _usernameController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _privateKeyController = TextEditingController();
  final TextEditingController _privateKeyPassphraseController =
      TextEditingController();
  ConnectionProfileAuthMethod _authMethod =
      ConnectionProfileAuthMethod.password;
  List<ConnectionProfileValidationError> _errors =
      const <ConnectionProfileValidationError>[];
  String? _passwordError;
  String? _privateKeyError;
  String? _privateKeyPassphraseError;
  String? _formError;
  bool _isSaving = false;

  @override
  void dispose() {
    _passwordController.clear();
    _clearPrivateKeyInputs();
    _displayNameController.dispose();
    _hostController.dispose();
    _portController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _privateKeyController.dispose();
    _privateKeyPassphraseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final MediaQueryData mediaQuery = MediaQuery.of(context);

    return Padding(
      padding: EdgeInsets.only(
        bottom: mediaQuery.viewInsets.bottom,
        left: 16,
        right: 16,
      ),
      child: ListView(
        shrinkWrap: true,
        children: <Widget>[
          Text(
            'Add SSH connection',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 12),
          const CredentialEncryptionNote(),
          const SizedBox(height: 16),
          TextField(
            controller: _displayNameController,
            enabled: !_isSaving,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: 'Display name',
              prefixIcon: Icon(Icons.label_outline),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _hostController,
            enabled: !_isSaving,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(
              labelText: 'Host',
              prefixIcon: const Icon(Icons.dns_outlined),
              errorText: _fieldError(ConnectionProfileValidationField.host),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _portController,
            enabled: !_isSaving,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(
              labelText: 'Port',
              prefixIcon: const Icon(Icons.tag_outlined),
              errorText: _fieldError(ConnectionProfileValidationField.port),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _usernameController,
            enabled: !_isSaving,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(
              labelText: 'Username',
              prefixIcon: const Icon(Icons.person_outline),
              errorText: _fieldError(ConnectionProfileValidationField.username),
            ),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<ConnectionProfileAuthMethod>(
            initialValue: _authMethod,
            decoration: const InputDecoration(
              labelText: 'Auth method',
              prefixIcon: Icon(Icons.lock_outline),
            ),
            items: ConnectionProfileAuthMethod.values.map(
              (ConnectionProfileAuthMethod method) {
                return DropdownMenuItem<ConnectionProfileAuthMethod>(
                  value: method,
                  child: Text(method.label),
                );
              },
            ).toList(growable: false),
            onChanged: _isSaving
                ? null
                : (ConnectionProfileAuthMethod? value) {
                    if (value == null) {
                      return;
                    }

                    setState(() {
                      _clearInputsForAuthMethodSwitch(value);
                      _authMethod = value;
                      _passwordError = null;
                      _privateKeyError = null;
                      _privateKeyPassphraseError = null;
                      _formError = null;
                    });
                  },
          ),
          if (_authMethod == ConnectionProfileAuthMethod.password) ...<Widget>[
            const SizedBox(height: 12),
            TextField(
              controller: _passwordController,
              enabled: !_isSaving,
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                labelText: 'Password',
                prefixIcon: const Icon(Icons.key_outlined),
                errorText: _passwordError,
              ),
            ),
          ],
          if (_authMethod ==
              ConnectionProfileAuthMethod.privateKey) ...<Widget>[
            const SizedBox(height: 12),
            TextField(
              controller: _privateKeyController,
              enabled: !_isSaving,
              maxLines: 8,
              minLines: 4,
              enableSuggestions: false,
              autocorrect: false,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              decoration: InputDecoration(
                labelText: 'Private key',
                alignLabelWithHint: true,
                prefixIcon: const Icon(Icons.vpn_key_outlined),
                errorText: _privateKeyError,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _privateKeyPassphraseController,
              enabled: !_isSaving,
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                labelText: 'Private key passphrase',
                prefixIcon: const Icon(Icons.password_outlined),
                errorText: _privateKeyPassphraseError,
              ),
            ),
          ],
          if (_formError != null) ...<Widget>[
            const SizedBox(height: 12),
            Text(
              _formError!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: 16),
          Row(
            children: <Widget>[
              OutlinedButton(
                onPressed: _isSaving
                    ? null
                    : () {
                        _cancel();
                      },
                child: const Text('Cancel'),
              ),
              const SizedBox(width: 12),
              FilledButton.icon(
                onPressed: _isSaving ? null : _save,
                icon: _isSaving
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.save_outlined),
                label: const Text('Save'),
              ),
            ],
          ),
          const SizedBox(height: 16),
        ],
      ),
    );
  }

  String? _fieldError(ConnectionProfileValidationField field) {
    for (final ConnectionProfileValidationError error in _errors) {
      if (error.field == field) {
        return error.message;
      }
    }

    return null;
  }

  Future<void> _save() async {
    final CredentialEnrollmentService credentialEnrollment = ref.read(
      credentialEnrollmentProvider,
    );
    final PrivateKeyCredentialEnrollmentService privateKeyEnrollment = ref.read(
      privateKeyCredentialEnrollmentProvider,
    );
    final ConnectionProfileAuthMethod authMethod = _authMethod;

    setState(() {
      _errors = const <ConnectionProfileValidationError>[];
      _passwordError = null;
      _privateKeyError = null;
      _privateKeyPassphraseError = null;
      _formError = null;
      _isSaving = true;
    });

    final String? credentialReference;
    try {
      credentialReference = await _enrollCredentialIfNeeded(
        credentialEnrollment: credentialEnrollment,
        privateKeyEnrollment: privateKeyEnrollment,
        authMethod: authMethod,
      );
    } on CredentialEnrollmentException catch (error) {
      if (!mounted) {
        return;
      }

      setState(() {
        _passwordController.clear();
        _formError = _credentialEnrollmentMessage(error.kind);
        _isSaving = false;
      });
      return;
    } on PrivateKeyCredentialEnrollmentException catch (error) {
      if (!mounted) {
        return;
      }

      setState(() {
        _clearPrivateKeyInputs();
        _applyPrivateKeyEnrollmentError(error.kind);
        _isSaving = false;
      });
      return;
    }

    if (!mounted) {
      await _deleteCredentialBestEffort(
        credentialEnrollment: credentialEnrollment,
        privateKeyEnrollment: privateKeyEnrollment,
        authMethod: authMethod,
        credentialReference: credentialReference,
      );
      return;
    }

    if (authMethod == ConnectionProfileAuthMethod.password &&
        credentialReference == null) {
      setState(() {
        _passwordError = 'Password is required';
        _isSaving = false;
      });
      return;
    }

    if (authMethod == ConnectionProfileAuthMethod.privateKey &&
        credentialReference == null) {
      setState(() {
        _privateKeyError = 'Private key is required';
        _isSaving = false;
      });
      return;
    }

    final int? port = int.tryParse(_portController.text.trim());
    final ConnectionProfileDraft draft = ConnectionProfileDraft(
      displayName: _displayNameController.text,
      host: _hostController.text,
      port: port ?? 0,
      username: _usernameController.text,
      authMethod: authMethod,
      credentialReference: credentialReference,
    );

    final ConnectionProfileSubmissionResult result;
    try {
      result = await ref.read(connectionProfilesProvider.notifier).saveDraft(
            draft,
          );
    } on Object {
      await _deleteCredentialBestEffort(
        credentialEnrollment: credentialEnrollment,
        privateKeyEnrollment: privateKeyEnrollment,
        authMethod: authMethod,
        credentialReference: credentialReference,
      );
      if (!mounted) {
        return;
      }

      setState(() {
        _clearCredentialInputs();
        _formError = 'Profile could not be saved';
        _isSaving = false;
      });
      return;
    }

    if (!mounted) {
      await _deleteCredentialBestEffort(
        credentialEnrollment: credentialEnrollment,
        privateKeyEnrollment: privateKeyEnrollment,
        authMethod: authMethod,
        credentialReference: credentialReference,
      );
      return;
    }

    switch (result) {
      case ConnectionProfileSubmissionSaved():
        _clearCredentialInputs();
        Navigator.of(context).pop();
      case ConnectionProfileSubmissionInvalid(:final errors):
        await _deleteCredentialBestEffort(
          credentialEnrollment: credentialEnrollment,
          privateKeyEnrollment: privateKeyEnrollment,
          authMethod: authMethod,
          credentialReference: credentialReference,
        );
        if (!mounted) {
          return;
        }

        setState(() {
          _clearCredentialInputs();
          _errors = errors;
          _isSaving = false;
        });
    }
  }

  Future<String?> _enrollPasswordIfNeeded(
    CredentialEnrollmentService credentialEnrollment,
  ) async {
    if (_authMethod != ConnectionProfileAuthMethod.password) {
      return null;
    }

    final String password = _passwordController.text;
    if (password.trim().isEmpty) {
      return null;
    }

    return credentialEnrollment.enrollPassword(password);
  }

  Future<String?> _enrollCredentialIfNeeded({
    required CredentialEnrollmentService credentialEnrollment,
    required PrivateKeyCredentialEnrollmentService privateKeyEnrollment,
    required ConnectionProfileAuthMethod authMethod,
  }) async {
    return switch (authMethod) {
      ConnectionProfileAuthMethod.password =>
        _enrollPasswordIfNeeded(credentialEnrollment),
      ConnectionProfileAuthMethod.privateKey =>
        _enrollPrivateKeyIfNeeded(privateKeyEnrollment),
    };
  }

  Future<String?> _enrollPrivateKeyIfNeeded(
    PrivateKeyCredentialEnrollmentService privateKeyEnrollment,
  ) async {
    final String privateKeyPem = _privateKeyController.text;
    if (privateKeyPem.trim().isEmpty) {
      return null;
    }

    final String passphrase = _privateKeyPassphraseController.text;
    return privateKeyEnrollment.enrollPrivateKey(
      privateKeyPem: privateKeyPem,
      passphrase: passphrase.isEmpty ? null : passphrase,
    );
  }

  String _credentialEnrollmentMessage(CredentialEnrollmentFailureKind kind) {
    return switch (kind) {
      CredentialEnrollmentFailureKind.emptyPassword => 'Password is required',
      CredentialEnrollmentFailureKind.referenceGenerationFailed ||
      CredentialEnrollmentFailureKind.writeFailed =>
        'Password could not be saved',
      CredentialEnrollmentFailureKind.invalidReference ||
      CredentialEnrollmentFailureKind.deleteFailed =>
        'Profile could not be saved',
    };
  }

  void _applyPrivateKeyEnrollmentError(
    PrivateKeyCredentialEnrollmentFailureKind kind,
  ) {
    switch (kind) {
      case PrivateKeyCredentialEnrollmentFailureKind.emptyPrivateKey:
        _privateKeyError = 'Private key is required';
      case PrivateKeyCredentialEnrollmentFailureKind.missingPassphrase:
        _privateKeyPassphraseError = 'Passphrase is required';
      case PrivateKeyCredentialEnrollmentFailureKind.unnecessaryPassphrase:
        _privateKeyPassphraseError = 'Passphrase is not needed for this key';
      case PrivateKeyCredentialEnrollmentFailureKind.invalidPrivateKey:
        _formError = 'Private key could not be saved';
      case PrivateKeyCredentialEnrollmentFailureKind.referenceGenerationFailed:
      case PrivateKeyCredentialEnrollmentFailureKind.writeFailed:
        _formError = 'Private key could not be saved';
      case PrivateKeyCredentialEnrollmentFailureKind.invalidReference:
      case PrivateKeyCredentialEnrollmentFailureKind.deleteFailed:
        _formError = 'Profile could not be saved';
    }
  }

  void _cancel() {
    _clearCredentialInputs();
    Navigator.of(context).pop();
  }

  void _clearInputsForAuthMethodSwitch(ConnectionProfileAuthMethod nextMethod) {
    if (nextMethod == _authMethod) {
      return;
    }

    switch (_authMethod) {
      case ConnectionProfileAuthMethod.password:
        _passwordController.clear();
      case ConnectionProfileAuthMethod.privateKey:
        _clearPrivateKeyInputs();
    }
  }

  void _clearCredentialInputs() {
    _passwordController.clear();
    _clearPrivateKeyInputs();
  }

  void _clearPrivateKeyInputs() {
    _privateKeyController.clear();
    _privateKeyPassphraseController.clear();
  }
}

const String _hostKeyTrustClearedMessage = 'Host key trust cleared';
const String _hostKeyTrustUnavailableMessage = 'Host key trust unavailable';

// Host-key trust is pinned per (canonical host, port) rather than per profile,
// so deleting one profile may only drop the pin when no other saved profile
// still targets it — otherwise the survivor would be re-prompted for a host it
// already trusts.
bool _isLastProfileForTarget({
  required ConnectionProfile profile,
  required List<ConnectionProfile> profiles,
}) {
  final String canonicalHost = HostKeyTrustStore.canonicalizeHost(profile.host);

  return !profiles.any((ConnectionProfile other) {
    return other.id != profile.id &&
        other.port == profile.port &&
        HostKeyTrustStore.canonicalizeHost(other.host) == canonicalHost;
  });
}

// Reports whether the trust was dropped instead of throwing: a user reaching
// for this is already locked out, so a failure must stay a neutral message.
Future<bool> _forgetHostKeySafely(
  HostKeyTrustRepository trustRepository,
  ConnectionProfile profile,
) async {
  try {
    await trustRepository.forgetHost(host: profile.host, port: profile.port);
    return true;
  } on Object {
    return false;
  }
}

Future<void> _deletePasswordCredentialBestEffort(
  CredentialEnrollmentService credentialEnrollment,
  String? credentialReference,
) async {
  if (credentialReference == null) {
    return;
  }

  try {
    await credentialEnrollment.deletePasswordCredential(credentialReference);
  } on Object {
    return;
  }
}

Future<void> _deletePrivateKeyCredentialBestEffort(
  PrivateKeyCredentialEnrollmentService privateKeyEnrollment,
  String? credentialReference,
) async {
  if (credentialReference == null) {
    return;
  }

  try {
    await privateKeyEnrollment.deletePrivateKeyCredential(credentialReference);
  } on Object {
    return;
  }
}

Future<void> _deleteCredentialBestEffort({
  required CredentialEnrollmentService credentialEnrollment,
  required PrivateKeyCredentialEnrollmentService privateKeyEnrollment,
  required ConnectionProfileAuthMethod authMethod,
  required String? credentialReference,
}) async {
  switch (authMethod) {
    case ConnectionProfileAuthMethod.password:
      await _deletePasswordCredentialBestEffort(
        credentialEnrollment,
        credentialReference,
      );
    case ConnectionProfileAuthMethod.privateKey:
      await _deletePrivateKeyCredentialBestEffort(
        privateKeyEnrollment,
        credentialReference,
      );
  }
}
