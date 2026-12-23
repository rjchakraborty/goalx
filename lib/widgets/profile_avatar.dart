import 'package:flutter/material.dart';

/// Keep a readable identity while a remote provider photo loads or fails.
class ProfileAvatar extends StatelessWidget {
  const ProfileAvatar(
      {super.key, required this.initials, this.photoUrl, this.radius = 28});

  final String initials;
  final String? photoUrl;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final fallback = CircleAvatar(
      radius: radius,
      backgroundColor: colors.primary,
      child: Text(initials.trim().isEmpty ? '?' : initials,
          style: TextStyle(
              color: colors.onPrimary,
              fontSize: radius * .7,
              fontWeight: FontWeight.bold)),
    );
    final url = photoUrl?.trim();
    final uri = url == null ? null : Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      return fallback;
    }
    return ClipOval(
      child: SizedBox.square(
        dimension: radius * 2,
        child: Stack(fit: StackFit.expand, children: [
          fallback,
          Image.network(url!,
              key: ValueKey(url),
              fit: BoxFit.cover,
              webHtmlElementStrategy: WebHtmlElementStrategy.prefer,
              excludeFromSemantics: true,
              errorBuilder: (_, __, ___) => fallback),
        ]),
      ),
    );
  }
}
