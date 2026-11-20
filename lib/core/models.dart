/// The screen/keyguard event types reported by the Android usage-events API.
enum ScreenEventType {
  screenInteractive,
  screenNonInteractive,
  keyguardShown,
  keyguardHidden,
  userInteraction,
  deviceShutdown;

  static ScreenEventType? fromWire(String value) {
    switch (value) {
      case 'SCREEN_INTERACTIVE':
        return ScreenEventType.screenInteractive;
      case 'SCREEN_NON_INTERACTIVE':
        return ScreenEventType.screenNonInteractive;
      case 'KEYGUARD_SHOWN':
        return ScreenEventType.keyguardShown;
      case 'DEVICE_SHUTDOWN':
        return ScreenEventType.deviceShutdown;
      case 'USER_INTERACTION':
        return ScreenEventType.userInteraction;
      case 'KEYGUARD_HIDDEN':
        return ScreenEventType.keyguardHidden;
      default:
        return null;
    }
  }
}

class ScreenEvent {
  const ScreenEvent({required this.type, required this.timestamp});

  final ScreenEventType type;
  final DateTime timestamp;

  factory ScreenEvent.fromWire(Map<Object?, Object?> map) {
    final type = ScreenEventType.fromWire(map['type'] as String);
    if (type == null) {
      throw ArgumentError('Unknown screen event type: ${map['type']}');
    }
    return ScreenEvent(
      type: type,
      timestamp: DateTime.fromMillisecondsSinceEpoch(map['ts']! as int),
    );
  }

  @override
  String toString() => 'ScreenEvent($type, $timestamp)';
}
