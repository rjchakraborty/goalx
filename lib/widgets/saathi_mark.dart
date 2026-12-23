import 'package:flutter/material.dart';

class SaathiMark extends StatelessWidget {
  const SaathiMark({
    super.key,
    required this.size,
    required this.color,
  });

  static const assetPath = 'assets/images/icons/saathi_mark.png';

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: ColorFiltered(
        colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
        child: Image.asset(
          assetPath,
          fit: BoxFit.contain,
          filterQuality: FilterQuality.high,
          excludeFromSemantics: true,
        ),
      ),
    );
  }
}
