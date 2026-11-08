import 'package:flutter/foundation.dart';

/// Provider boundary for future in-app turn-by-turn navigation.
///
/// Keep the cockpit independent from the eventual routing vendor. Candidate
/// implementations can wrap Mappls Navigation (potentially via a native Kotlin
/// bridge), a custom guidance layer driven by a licensed two-wheeler routing API,
/// HERE Navigate, or another approved provider without changing dashboard widgets.
abstract interface class NavigationProvider {
  ValueListenable<NavigationState> get state;

  Future<void> initialize();
  Future<void> setDestination(double latitude, double longitude);
  Future<void> startGuidance();
  Future<void> stopGuidance();
  Future<void> recenter();
  Future<void> dispose();
}

@immutable
class NavigationState {
  const NavigationState({
    this.isReady = false,
    this.isNavigating = false,
    this.remainingDistanceMeters,
    this.remainingDurationSeconds,
    this.instruction,
    this.maneuver,
    this.error,
  });

  final bool isReady;
  final bool isNavigating;
  final double? remainingDistanceMeters;
  final int? remainingDurationSeconds;
  final String? instruction;
  final String? maneuver;
  final String? error;
}
