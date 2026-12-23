import 'package:flutter/material.dart';

class TextStyleManager {
  static TextStyle headerStyle(BuildContext context) {
    return Theme.of(context).textTheme.headlineMedium ??
        const TextStyle(
          fontFamily: 'Montserrat',
          fontSize: 24,
          fontWeight: FontWeight.bold,
        );
  }

  static TextStyle subtitleStyle(BuildContext context) {
    return Theme.of(context).textTheme.titleMedium ??
        const TextStyle(
          fontFamily: 'Montserrat',
          fontSize: 18,
          fontWeight: FontWeight.normal,
        );
  }

  // TextStyle for title
  static TextStyle titleStyle(BuildContext context) {
    return Theme.of(context).textTheme.titleLarge ??
        const TextStyle(
          fontFamily: 'Montserrat',
          fontSize: 18,
          fontWeight: FontWeight.bold,
        );
  }

  // TextStyle for labels
  static TextStyle labelStyle(BuildContext context) {
    return Theme.of(context).textTheme.bodyMedium ??
        const TextStyle(
          fontFamily: 'Montserrat',
          fontSize: 14,
          fontWeight: FontWeight.normal,
        );
  }

  // TextStyle for body text
  static TextStyle bodyStyle(BuildContext context) {
    return Theme.of(context).textTheme.bodyMedium ??
        const TextStyle(
          fontFamily: 'Montserrat',
          fontSize: 16,
          fontWeight: FontWeight.normal,
        );
  }

  // TextStyle for captions
  static TextStyle captionStyle(BuildContext context) {
    return Theme.of(context).textTheme.bodySmall ??
        const TextStyle(
          fontFamily: 'Montserrat',
          fontSize: 12,
          fontWeight: FontWeight.normal,
        );
  }

  // Button text style
  static TextStyle buttonStyle(BuildContext context) {
    return const TextStyle(
      fontWeight: FontWeight.bold,
      fontFamily: 'Montserrat',
    );
  }
}
