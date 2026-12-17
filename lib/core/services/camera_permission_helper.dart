import 'package:flutter/services.dart';

enum CameraPermissionState {
  granted,
  denied,
  permanentlyDenied,
  unknown,
}

/// Bridges Android native permission status & App Settings intent without extra plugins.
class CameraPermissionHelper {
  static const MethodChannel channel =
      MethodChannel('com.example.streakwok/permissions');

  static Future<void> markCameraRequested() async {
    try {
      await channel.invokeMethod<void>('markCameraRequested');
    } catch (_) {
      // Ignore on unsupported platforms or headless tests.
    }
  }

  static Future<CameraPermissionState> checkCameraPermissionState() async {
    try {
      final raw = await channel.invokeMethod<String>('checkCameraPermissionState');
      switch (raw) {
        case 'granted':
          return CameraPermissionState.granted;
        case 'permanentlyDenied':
          return CameraPermissionState.permanentlyDenied;
        case 'denied':
          return CameraPermissionState.denied;
        default:
          return CameraPermissionState.unknown;
      }
    } catch (_) {
      return CameraPermissionState.unknown;
    }
  }

  static Future<bool> openAppSettings() async {
    try {
      final opened = await channel.invokeMethod<bool>('openAppSettings');
      return opened ?? false;
    } catch (_) {
      return false;
    }
  }
}
