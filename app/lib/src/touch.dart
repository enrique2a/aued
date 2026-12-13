import 'package:flutter/foundation.dart';

/// Phones and tablets: larger targets, no shortcut labels, a scroll bar
/// that fades. Flutter's tests count as Android unless a test says
/// otherwise.
bool get touchPlatform => switch (defaultTargetPlatform) {
  TargetPlatform.android || TargetPlatform.iOS => true,
  _ => false,
};

/// iOS apps don't quit themselves, so there is no Quit there.
bool get canQuit => defaultTargetPlatform != TargetPlatform.iOS;
