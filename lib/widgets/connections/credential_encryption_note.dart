import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/providers/sensitive_value_store_provider.dart';
import 'package:telemux/services/security/biometric_key_channel.dart';

// Reassurance shown on the add-connection form. Watches biometric availability so
// the wording is honest about the protection actually in force: fingerprint-bound
// when a strong biometric key exists, plain at-rest encryption otherwise
// (including while availability is still loading or fails to resolve). The claim
// lives in one widget so it can be upgraded without touching the form layout.
class CredentialEncryptionNote extends ConsumerWidget {
  const CredentialEncryptionNote({super.key});

  static const String atRestMessage =
      'Passwords and keys are stored encrypted on this device.';
  static const String biometricMessage =
      'Passwords and keys are encrypted on this device and protected by your '
      'fingerprint.';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;
    final AsyncValue<BiometricKeyAvailability> availability = ref.watch(
      biometricAvailabilityProvider,
    );
    final String message = availability.when(
      data: (BiometricKeyAvailability value) {
        return value == BiometricKeyAvailability.available
            ? biometricMessage
            : atRestMessage;
      },
      error: (Object error, StackTrace stackTrace) => atRestMessage,
      loading: () => atRestMessage,
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(
              Icons.lock_outline,
              size: 18,
              color: colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
