import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_theme.dart';

class SoftCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final Color color;
  final Color? borderColor;
  final VoidCallback? onTap;

  const SoftCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(12),
    this.radius = 10,
    this.color = SoftColors.card,
    this.borderColor,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final decorated = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(radius),
        border: borderColor == null
            ? null
            : Border.all(color: borderColor!, width: 1.1),
        boxShadow: const [
          BoxShadow(
            color: SoftColors.shadow,
              blurRadius: 14,
              offset: Offset(0, 6),
          ),
        ],
      ),
      child: child,
    );
    if (onTap == null) return decorated;
    return InkWell(
      borderRadius: BorderRadius.circular(radius),
      onTap: onTap,
      child: decorated,
    );
  }
}

class SoftIconButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;
  final Color color;
  final Color background;
  final double size;
  final String? tooltip;

  const SoftIconButton({
    super.key,
    required this.icon,
    this.onTap,
    this.color = SoftColors.text,
    this.background = SoftColors.card,
    this.size = 40,
    this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    final button = InkWell(
      borderRadius: BorderRadius.circular(size / 2),
      onTap: onTap,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: background,
          shape: BoxShape.circle,
          boxShadow: const [
            BoxShadow(
              color: SoftColors.shadow,
              blurRadius: 12,
              offset: Offset(0, 5),
            ),
          ],
        ),
        child: Icon(icon, color: color, size: size * 0.45),
      ),
    );
    if (tooltip == null) return button;
    return Tooltip(message: tooltip!, child: button);
  }
}

class SoftPill extends StatelessWidget {
  final String label;
  final Color color;
  final Color background;
  final IconData? icon;

  const SoftPill({
    super.key,
    required this.label,
    this.color = SoftColors.mint,
    this.background = SoftColors.mintSoft,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 15, color: color),
            const SizedBox(width: 6),
          ],
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class GradientActionButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback? onTap;

  const GradientActionButton({
    super.key,
    required this.label,
    required this.icon,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Container(
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          gradient: const LinearGradient(
            colors: [Color(0xFFFF766D), Color(0xFFFF3F8F)],
          ),
          boxShadow: const [
            BoxShadow(
              color: Color(0x33FF4F7A),
              blurRadius: 16,
              offset: Offset(0, 7),
            ),
          ],
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: Colors.white, size: 18),
            const SizedBox(width: 6),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 14,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class DecorativeWaveform extends StatelessWidget {
  final String seed;
  final Color color;
  final double height;
  final int bars;

  const DecorativeWaveform({
    super.key,
    required this.seed,
    this.color = SoftColors.mint,
    this.height = 56,
    this.bars = 84,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: CustomPaint(
        painter: _WaveformPainter(seed: seed, color: color, bars: bars),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _WaveformPainter extends CustomPainter {
  final String seed;
  final Color color;
  final int bars;

  const _WaveformPainter({
    required this.seed,
    required this.color,
    required this.bars,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final hash = seed.codeUnits.fold<int>(17, (a, b) => (a * 37 + b) & 0x7fffffff);
    final paint = Paint()
      ..color = color.withValues(alpha: 0.72)
      ..strokeCap = StrokeCap.round
      ..strokeWidth = math.max(1.2, size.width / (bars * 2.8));
    final center = size.height / 2;
    final step = size.width / bars;
    for (var i = 0; i < bars; i++) {
      final envelope = math.exp(-i / (bars * 0.48));
      final wave = math.sin((i + hash % 17) * 0.72).abs();
      final jitter = (((hash >> (i % 12)) + i * 19) % 100) / 100;
      final h = (0.18 + 0.82 * wave * jitter) * envelope * size.height * 0.72;
      final x = i * step + step / 2;
      canvas.drawLine(Offset(x, center - h / 2), Offset(x, center + h / 2), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _WaveformPainter oldDelegate) =>
      oldDelegate.seed != seed ||
      oldDelegate.color != color ||
      oldDelegate.bars != bars;
}

Color trackAccent(int index) {
  const colors = [
    SoftColors.mint,
    SoftColors.purple,
    SoftColors.blue,
    Color(0xFF56D6C4),
    Color(0xFFFF7AA2),
  ];
  return colors[index % colors.length];
}
