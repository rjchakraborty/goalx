import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Internal visual prototypes only. No runtime wrapper, handoff or app acceptance.
enum ContextArtPrototype { records, archive, search }
class GoalXContextPrototypePainter extends CustomPainter {
  GoalXContextPrototypePainter({required this.kind,required this.accent,
    required this.surface,this.progress=1,this.animation,this.enterFraction=.4}) : super(repaint:animation);
  final ContextArtPrototype kind;
  final Color accent,surface;
  final double progress;
  final Animation<double>? animation;
  final double enterFraction;
  @override
  void paint(Canvas canvas,Size size){
    final t=(animation?.value??progress).clamp(0.0,1.0);
    final fraction=enterFraction.clamp(.001,.999);
    final enter=Curves.easeOutCubic.transform((t/fraction).clamp(0.0,1.0));
    final detail=Curves.easeInOutCubic.transform(((t-fraction)/(1-fraction)).clamp(0.0,1.0));
    final scale=math.min(size.width/144,size.height/96);
    canvas.save();canvas.translate((size.width-144*scale)/2,(size.height-96*scale)/2);canvas.scale(scale);
    canvas.drawOval(const Rect.fromLTWH(12,8,124,80),Paint()..color=accent.withValues(alpha:.06));
    final stroke=Paint()..color=accent..style=PaintingStyle.stroke..strokeWidth=2
      ..strokeCap=StrokeCap.round..strokeJoin=StrokeJoin.round;
    final route=Path()..moveTo(32,74)..cubicTo(56,80,55,62,73,62);
    final metric=route.computeMetrics().first;
    canvas.drawPath(metric.extractPath(0,metric.length*(.3+.7*detail)),stroke);
    canvas.save();canvas.translate(32,63+4*(1-enter));
    canvas.rotate(-3*(1-enter)*math.pi/180);
    final waypoint=RRect.fromRectAndRadius(const Rect.fromLTWH(-16,-16,32,32),const Radius.circular(12));
    canvas.drawRRect(waypoint,Paint()..color=surface);canvas.drawRRect(waypoint,stroke);
    canvas.drawLine(const Offset(-7,-5),const Offset(6,-5),stroke);
    canvas.drawLine(const Offset(-7,3),const Offset(2,3),stroke);
    canvas.restore();
    switch(kind){
      case ContextArtPrototype.records:
        // Hollow marks reveal together; no sequential loading cadence, synthetic record or success.
        for(var i=0;i<3;i++){
          final a=detail;
          final outline=Paint()..color=accent.withValues(alpha:.25+.75*a)
            ..style=PaintingStyle.stroke..strokeWidth=2;
          canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(86,29+i*13,32,8),const Radius.circular(3)),outline);
        }
      case ContextArtPrototype.archive:
        // A resting recovery folder; no papers disappear or fly into it.
        canvas.save();canvas.translate(0,2*(1-detail));
        final folder=Path()..moveTo(84,34)..lineTo(96,34)..lineTo(100,38)
          ..lineTo(118,38)..lineTo(118,62)..lineTo(84,62)..close();
        canvas.drawPath(folder,Paint()..color=surface);canvas.drawPath(folder,stroke);
        canvas.drawLine(Offset(86,43+1*(1-detail)),Offset(116,43+1*(1-detail)),stroke);
        canvas.restore();
      case ContextArtPrototype.search:
        // One small lens settles beside the route; data never vanishes.
        canvas.save();canvas.translate(-6*(1-detail),0);
        canvas.drawCircle(const Offset(101,39),11,stroke);
        canvas.drawLine(const Offset(109,47),const Offset(120,58),stroke);
        canvas.restore();
    }
    canvas.restore();
  }
  @override
  bool? hitTest(Offset position)=>false;
  @override
  bool shouldRepaint(covariant GoalXContextPrototypePainter old)=>old.kind!=kind||old.accent!=accent||old.surface!=surface||old.progress!=progress||old.animation!=animation||old.enterFraction!=enterFraction;
  @override
  bool shouldRebuildSemantics(covariant GoalXContextPrototypePainter old)=>false;
}
