import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/helpers/ble_status.dart';
import 'package:flutter/material.dart';

class ConnectionStatus extends StatelessWidget {
  const ConnectionStatus({
    super.key,
    required this.connected,
    required this.connecting,
    this.bluetoothOff = false,
  });

  final bool connected;
  final bool connecting;
  final bool bluetoothOff;

  String _label(AppLocalizations localizations, BlePhase phase) {
    if (connected) {
      return localizations.status_connected;
    }
    switch (phase) {
      case BlePhase.pinRequired:
        return localizations.status_pin_required;
      case BlePhase.pinError:
        return localizations.status_pin_error;
      case BlePhase.failedRetrying:
        return localizations.status_failed_retrying;
      case BlePhase.connecting:
        return localizations.status_connecting;
      case BlePhase.waiting:
        break;
    }
    if (connecting) {
      return localizations.status_connecting;
    }
    if (bluetoothOff) {
      return localizations.status_bluetooth_off;
    }
    return localizations.status_waiting_for_device;
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<BlePhase>(
      valueListenable: BleStatus.phase,
      builder: (context, phase, _) {
        final localizations = AppLocalizations.of(context)!;
        final showBluetoothOffIcon =
            !connected &&
            !connecting &&
            phase == BlePhase.waiting &&
            bluetoothOff;
        return Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(
                width: 44,
                height: 44,
                child: showBluetoothOffIcon
                    ? Icon(
                        Icons.bluetooth_disabled,
                        size: 38,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      )
                    : const CircularProgressIndicator(strokeWidth: 3),
              ),
              const SizedBox(height: 18),
              Text(
                _label(localizations, phase),
                style: const TextStyle(fontSize: 16),
              ),
            ],
          ),
        );
      },
    );
  }
}
