import 'package:flutter/material.dart';

/// GoalX's restrained neutral and blue palette.
///
/// Black and white remain the primary financial-action colors. Blue is reserved
/// for focus, selection, progress, links, and informational surfaces.
abstract final class GoalXPalette {
  // Light neutrals.
  static const lightCanvas = Color(0xFFF7F7F5);
  static const lightSurface = Color(0xFFFFFFFF);
  static const lightSurfaceMuted = Color(0xFFF1F1EF);
  static const lightSurfaceHigh = Color(0xFFEAEAE7);
  static const lightBorder = Color(0xFFE5E5E2);
  static const lightTextPrimary = Color(0xFF191919);
  static const lightTextSecondary = Color(0xFF62605A);

  // Dark neutrals.
  static const darkCanvas = Color(0xFF171717);
  static const darkSurface = Color(0xFF202020);
  static const darkSurfaceMuted = Color(0xFF282828);
  static const darkSurfaceHigh = Color(0xFF303030);
  static const darkBorder = Color(0xFF343434);
  static const darkTextPrimary = Color(0xFFF7F7F5);
  static const darkTextSecondary = Color(0xFFB5B5B5);

  // Light blue roles.
  static const lightAccent = Color(0xFF2563EB);
  static const lightAccentStrong = Color(0xFF1D4ED8);
  static const lightAccentSurface = Color(0xFFEFF6FF);
  static const lightAccentForeground = Color(0xFF1E3A8A);
  static const lightAccentSecondaryForeground = Color(0xFF1E40AF);
  static const lightAccentBorder = Color(0xFFBFDBFE);

  // Dark blue roles.
  static const darkAccent = Color(0xFF8AB4F8);
  static const darkAccentStrong = Color(0xFFBFDBFE);
  static const darkAccentSurface = Color(0xFF172554);
  static const darkAccentForeground = Color(0xFFDBEAFE);
  static const darkAccentSecondaryForeground = Color(0xFFBFDBFE);
  static const darkAccentBorder = Color(0xFF315A94);
}
