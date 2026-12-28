import 'dart:async';
import 'dart:typed_data';

import 'package:chameleonultragui/connector/serial_abstract.dart';
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/page/connect.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeSerial extends AbstractSerial {
  FakeSerial({
    this.bleSupported = false,
    this.usbSupported = true,
    this.bluetoothOff = false,
    this.enableResult = false,
  }) : super(log: Logger(level: Level.off));

  final bool bleSupported;
  final bool usbSupported;
  bool bluetoothOff;
  final bool enableResult;
  int enableRequests = 0;

  List<Chameleon> devices = [];
  dynamic connectedPort;

  @override
  bool get supportsBle => bleSupported;

  @override
  bool get supportsUsb => usbSupported;

  @override
  bool get isBluetoothOff => bluetoothOff;

  @override
  Future<bool> requestEnableBluetooth() async {
    enableRequests++;
    if (enableResult) {
      bluetoothOff = false;
      notifyConnectionStateChanged();
    }
    return enableResult;
  }

  @override
  bool isManualConnectionSupported() => true;

  Completer<List<Chameleon>>? pendingScan;

  @override
  Future<List<Chameleon>> availableChameleons(bool onlyDFU) async {
    if (pendingScan != null) {
      return pendingScan!.future;
    }
    return devices;
  }

  @override
  Future<bool> connectSpecificDevice(dynamic devicePort) async {
    connectedPort = devicePort;
    connected = true;
    activeDevicePort = devicePort;
    return true;
  }

  @override
  Future<bool> performDisconnect() async {
    connected = false;
    activeDevicePort = null;
    return true;
  }

  @override
  Future<bool> write(Uint8List command, {bool firmware = false}) async => true;
}

Future<ChameleonGUIState> _state(FakeSerial serial) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = SharedPreferencesProvider();
  await prefs.load();
  prefs.setAutoScanEnabled(false);
  final state = ChameleonGUIState(prefs)
    ..log = Logger(level: Level.off)
    ..connector = serial;
  return state;
}

Future<void> _pump(WidgetTester tester, ChameleonGUIState state) async {
  await tester.pumpWidget(
    ChangeNotifierProvider.value(
      value: state,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const ConnectPage(),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  testWidgets('manual list stays available when auto connect is off', (
    tester,
  ) async {
    final serial = FakeSerial()
      ..devices = [
        const Chameleon(
          port: 'COM7',
          device: ChameleonDevice.ultra,
          type: ConnectionType.usb,
          dfu: false,
        ),
      ];
    final state = await _state(serial);
    await _pump(tester, state);

    expect(find.byKey(const ValueKey('connect_device_COM7')), findsOneWidget);
    expect(find.byKey(const ValueKey('connect_manual_entry')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('connect_device_COM7')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(serial.connectedPort, 'COM7');
  });

  testWidgets('DFU device opens the recovery dialog', (tester) async {
    final serial = FakeSerial()
      ..devices = [
        const Chameleon(
          port: 'COM9',
          device: ChameleonDevice.ultra,
          type: ConnectionType.usb,
          dfu: true,
        ),
      ];
    final state = await _state(serial);
    await _pump(tester, state);

    await tester.tap(find.byKey(const ValueKey('connect_device_COM9')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Chameleon is in DFU mode.'), findsOneWidget);
    expect(find.text('Flash'), findsOneWidget);
  });

  testWidgets('manual connect entry opens the port dialog', (tester) async {
    final serial = FakeSerial();
    final state = await _state(serial);
    await _pump(tester, state);

    await tester.tap(find.byKey(const ValueKey('connect_manual_entry')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Connect manually'),
      ),
      findsOneWidget,
    );
  });

  testWidgets(
    'shows bluetooth-off prompt without blocking USB devices when BLE and USB are both supported',
    (tester) async {
      final serial = FakeSerial(
        bleSupported: true,
        usbSupported: true,
        bluetoothOff: true,
        enableResult: true,
      )..devices = [
          const Chameleon(
            port: '/dev/bus/usb/001/002',
            device: ChameleonDevice.ultra,
            type: ConnectionType.usb,
            dfu: false,
          ),
        ];
      final state = await _state(serial);
      serial.connectionStateCallback = state.onConnectorStateChanged;
      await _pump(tester, state);

      // Must not show "Connecting..." when Bluetooth is off.
      expect(find.text('Connecting…'), findsNothing);
      expect(find.text('Bluetooth is turned off'), findsNWidgets(2));
      expect(
        find.text('Turn on Bluetooth to scan BLE devices, or connect via USB.'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('connect_enable_bluetooth_button')),
        findsOneWidget,
      );

      // USB device must still be listed and connectable.
      final usbTile = find.byKey(
        const ValueKey('connect_device_/dev/bus/usb/001/002'),
      );
      expect(usbTile, findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('connect_enable_bluetooth_button')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(serial.enableRequests, 1);
      expect(
        find.byKey(const ValueKey('connect_bluetooth_off_banner')),
        findsNothing,
      );

      await tester.tap(usbTile);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(serial.connectedPort, '/dev/bus/usb/001/002');
    },
  );

  testWidgets(
    'does not show Connecting when bluetooth is off even if pendingConnection is true',
    (tester) async {
      final serial = FakeSerial(
        bleSupported: true,
        usbSupported: true,
        bluetoothOff: true,
      )..pendingConnection = true;
      final state = await _state(serial);
      await _pump(tester, state);

      expect(find.text('Connecting…'), findsNothing);
      expect(find.text('Bluetooth is turned off'), findsNWidgets(2));
    },
  );

  testWidgets('shows BLE-only hint when USB is unsupported', (tester) async {
    final serial = FakeSerial(
      bleSupported: true,
      usbSupported: false,
      bluetoothOff: true,
    );
    final state = await _state(serial);
    await _pump(tester, state);

    expect(
      find.text('Turn on Bluetooth to connect to your device.'),
      findsOneWidget,
    );
  });

  testWidgets('does not show bluetooth-off banner on USB-only platforms', (
    tester,
  ) async {
    final serial = FakeSerial(bleSupported: false, usbSupported: true);
    final state = await _state(serial);
    await _pump(tester, state);

    expect(
      find.byKey(const ValueKey('connect_bluetooth_off_banner')),
      findsNothing,
    );
  });

  testWidgets('shows at most one spinner during initial scan', (tester) async {
    final scanCompleter = Completer<List<Chameleon>>();
    final serial = FakeSerial(bleSupported: true, usbSupported: true)
      ..pendingScan = scanCompleter;
    final state = await _state(serial);

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const ConnectPage(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    scanCompleter.complete(const []);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });
}
