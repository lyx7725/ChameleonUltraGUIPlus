import 'dart:async';
import 'dart:io';

import 'package:chameleonultragui/connector/serial_abstract.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:flutter/services.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:url_launcher/url_launcher.dart';

// Regular
Uuid nrfUUID = Uuid.parse("6E400001-B5A3-F393-E0A9-E50E24DCCA9E");
Uuid uartRX = Uuid.parse("6E400002-B5A3-F393-E0A9-E50E24DCCA9E");
Uuid uartTX = Uuid.parse("6E400003-B5A3-F393-E0A9-E50E24DCCA9E");

// DFU
Uuid dfuUUID = Uuid.parse("FE59");
Uuid dfuControl = Uuid.parse("8EC90001-F315-4F60-9FB8-838830DAEA50");
Uuid dfuFirmware = Uuid.parse("8EC90002-F315-4F60-9FB8-838830DAEA50");

class BLESerial extends AbstractSerial {
  static const MethodChannel _bluetoothChannel = MethodChannel(
    'io.chameleon.ultra/bluetooth',
  );

  FlutterReactiveBle flutterReactiveBle = FlutterReactiveBle();
  QualifiedCharacteristic? txCharacteristic;
  QualifiedCharacteristic? rxCharacteristic;
  QualifiedCharacteristic? firmwareCharacteristic;
  Stream<List<int>>? receivedDataStream;
  StreamSubscription<ConnectionStateUpdate>? connection;
  StreamSubscription<BleStatus>? _statusSubscription;
  BleStatus _bleAdapterStatus = BleStatus.unknown;
  Map<String, Chameleon> chameleonMap = {};
  bool inSearch = false;

  BLESerial({required super.log}) {
    try {
      _bleAdapterStatus = flutterReactiveBle.status;
      _statusSubscription = flutterReactiveBle.statusStream.listen((status) {
        if (_bleAdapterStatus != status) {
          _bleAdapterStatus = status;
          notifyConnectionStateChanged();
        }
      }, onError: (_) {});
    } catch (_) {}
  }

  @override
  bool get supportsBle => true;

  Future<void> dispose() async {
    await _statusSubscription?.cancel();
    _statusSubscription = null;
  }

  @override
  bool get supportsUsb => false;

  @override
  bool get isBluetoothOff {
    try {
      final status = flutterReactiveBle.status;
      if (status != BleStatus.unknown) {
        _bleAdapterStatus = status;
      }
    } catch (_) {}
    return _bleAdapterStatus == BleStatus.poweredOff;
  }

  @override
  Future<bool> requestEnableBluetooth() async {
    try {
      if (Platform.isAndroid) {
        final enabled = await _bluetoothChannel.invokeMethod<bool>(
          'requestEnableBluetooth',
        );
        if (enabled == true) {
          _bleAdapterStatus = BleStatus.ready;
          notifyConnectionStateChanged();
          return true;
        }
        return false;
      }
      if (Platform.isMacOS) {
        final uri = Uri.parse(
          'x-apple.systempreferences:com.apple.BluetoothSettings',
        );
        if (await canLaunchUrl(uri)) {
          return await launchUrl(uri);
        }
      }
    } catch (e) {
      log.w('Failed to request enabling Bluetooth: $e');
    }
    return false;
  }

  Future<List> availableDevices() async {
    if (isBluetoothOff) {
      return [];
    }
    if (inSearch) {
      log.w("Multiple searches in one time not allowed! FIXME");
      return [];
    }

    List<DiscoveredDevice> foundDevices = [];
    await performDisconnect();

    Completer<List<DiscoveredDevice>> completer =
        Completer<List<DiscoveredDevice>>();
    StreamSubscription<DiscoveredDevice>? subscription;
    Timer? scanTimer;

    inSearch = true;
    subscription = flutterReactiveBle.scanForDevices(
      withServices: [nrfUUID, dfuUUID],
      scanMode: ScanMode.lowLatency,
    ).listen((device) {
      if (!foundDevices.contains(device)) {
        for (var foundDevice in foundDevices) {
          if (foundDevice.id == device.id) {
            return;
          }
        }
        foundDevices.add(device);
      }
    }, onError: (e) {
      log.e("Got BLE search error: $e");
      scanTimer?.cancel();
      subscription?.cancel();
      inSearch = false;
      if (!completer.isCompleted) {
        completer.complete([]);
      }
    });

    scanTimer = Timer(const Duration(seconds: 2), () {
      subscription?.cancel();
      inSearch = false;
      if (!completer.isCompleted) {
        completer.complete(foundDevices);
        log.d('Found BLE devices: ${foundDevices.length}');
      }
    });

    return completer.future;
  }

  @override
  bool isManualConnectionSupported() {
    return false;
  }

  @override
  Future<List<Chameleon>> availableChameleons(bool onlyDFU) async {
    List<Chameleon> output = [];
    for (var bleDevice in await availableDevices()) {
      var dfuMode = false;
      if (bleDevice.name.startsWith('ChameleonUltra')) {
        device = ChameleonDevice.ultra;
      } else if (bleDevice.name.startsWith('ChameleonLite')) {
        device = ChameleonDevice.lite;
      } else if (bleDevice.name.startsWith('CU-')) {
        device = ChameleonDevice.ultra;
        dfuMode = true;
      } else if (bleDevice.name.startsWith('CL-')) {
        device = ChameleonDevice.lite;
        dfuMode = true;
      } else {
        // regular nRF device with UART
        continue;
      }

      connectionType = ConnectionType.ble;

      log.d("Found Chameleon ${chameleonDeviceName(device)}!");
      if (!onlyDFU || onlyDFU && dfuMode) {
        output.add(Chameleon(
            port: bleDevice.id,
            device: device,
            type: connectionType,
            dfu: dfuMode));
      }

      chameleonMap[bleDevice.id] = Chameleon(
          port: bleDevice.id,
          device: device,
          type: connectionType,
          dfu: dfuMode);
    }

    return output;
  }

  @override
  Future<bool> connectSpecificDevice(dynamic devicePort) async {
    // As BLE is unstable, we try to connect 5 times
    // And fail only then
    bool ret = false;
    for (var i = 0; i < 5; i++) {
      ret = await connectSpecificInternal(devicePort);
      if (ret) {
        break;
      }
    }

    return ret;
  }

  Future<bool> connectSpecificInternal(dynamic devicePort) async {
    final target = chameleonMap[devicePort];
    if (target == null || isBluetoothOff) {
      return false;
    }

    Completer<bool> completer = Completer<bool>();
    List<Uuid> services = [nrfUUID, uartRX, uartTX];
    if (target.dfu) {
      services = [dfuUUID, dfuControl, dfuFirmware];
    }

    await performDisconnect();
    pendingConnection = true;
    connection = flutterReactiveBle
        .connectToAdvertisingDevice(
      id: devicePort,
      withServices: services,
      prescanDuration: const Duration(seconds: 5),
    )
        .listen((connectionState) async {
      log.w(connectionState);
      if (connectionState.connectionState == DeviceConnectionState.connected) {
        if (target.dfu) {
          connected = true;
          pendingConnection = false;
          txCharacteristic = QualifiedCharacteristic(
              serviceId: dfuUUID,
              characteristicId: dfuControl,
              deviceId: connectionState.deviceId);
          receivedDataStream =
              flutterReactiveBle.subscribeToCharacteristic(txCharacteristic!);
          receivedDataStream!.listen((data) async {
            if (messageCallback != null) {
              try {
                await messageCallback(Uint8List.fromList(data));
              } catch (_) {
                log.w(
                    "Received unexpected data: ${data.length} bytes");
              }
            }
          }, onError: (dynamic error) async {
            await performDisconnect();
            log.e(error);
          });

          rxCharacteristic = QualifiedCharacteristic(
              serviceId: dfuUUID,
              characteristicId: dfuControl,
              deviceId: connectionState.deviceId);

          firmwareCharacteristic = QualifiedCharacteristic(
              serviceId: dfuUUID,
              characteristicId: dfuFirmware,
              deviceId: connectionState.deviceId);

          portName = devicePort;
          device = target.device;
          activeDevicePort = devicePort;

          isDFU = true;
          if (!completer.isCompleted) {
            completer.complete(true);
          }
        } else {
          txCharacteristic = QualifiedCharacteristic(
              serviceId: nrfUUID,
              characteristicId: uartTX,
              deviceId: connectionState.deviceId);
          receivedDataStream =
              flutterReactiveBle.subscribeToCharacteristic(txCharacteristic!);
          receivedDataStream!.listen((data) async {
            if (messageCallback != null) {
              try {
                await messageCallback(Uint8List.fromList(data));
              } catch (_) {
                log.w(
                    "Received unexpected data: ${data.length} bytes");
              }
            }
          }, onError: (dynamic error) async {
            await performDisconnect();
            log.e(error);
          });

          rxCharacteristic = QualifiedCharacteristic(
              serviceId: nrfUUID,
              characteristicId: uartRX,
              deviceId: connectionState.deviceId);

          try {
            await flutterReactiveBle.writeCharacteristicWithResponse(
                rxCharacteristic!,
                value: Uint8List.fromList([
                  0x11,
                  0xef,
                  0x03,
                  0xfb,
                  0x00,
                  0x00,
                  0x00,
                  0x00,
                  0x02,
                  0x00
                ]));

            connected = true;
            portName = devicePort;
            device = target.device;
            activeDevicePort = devicePort;

            connectionType = ConnectionType.ble;
            isDFU = false;

            if (!completer.isCompleted) {
              completer.complete(true);
            }
          } catch (_) {
            if (!completer.isCompleted) {
              completer.complete(false);
            }
          }
        }
      } else if (connectionState.connectionState ==
          DeviceConnectionState.disconnected) {
        await performDisconnect();
        if (!completer.isCompleted) {
          completer.complete(false);
        }
      }
    }, onError: (Object error) {
      log.e(error);
      if (!completer.isCompleted) {
        completer.complete(false);
      }
    });

    return completer.future;
  }

  @override
  Future<bool> performDisconnect() async {
    final hadState = hasConnectionState || connection != null;
    resetConnectionState();
    txCharacteristic = null;
    rxCharacteristic = null;
    firmwareCharacteristic = null;
    receivedDataStream = null;
    if (connection != null) {
      await connection!.cancel();
      connection = null;
      connected = false;
      if (hadState) {
        notifyConnectionStateChanged();
      }
      return true;
    }
    connected = false; // For debug button
    if (hadState) {
      notifyConnectionStateChanged();
    }
    return false;
  }

  @override
  Future<bool> write(Uint8List command, {bool firmware = false}) async {
    if (firmware) {
      await flutterReactiveBle.writeCharacteristicWithoutResponse(
          firmwareCharacteristic!,
          value: command);
    } else {
      await flutterReactiveBle
          .writeCharacteristicWithResponse(rxCharacteristic!, value: command);
    }

    return true;
  }
}
