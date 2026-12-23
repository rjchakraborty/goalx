import 'dart:convert';
import 'dart:ui' show Color;

import 'package:goal_x/theme/goalx_palette.dart';

/// Snapshot row representing one GoalX goal inside a deterministic plan report.
class PlanGoalSnapshot {
  const PlanGoalSnapshot({
    required this.title,
    required this.savedAmount,
    required this.targetAmount,
    this.scheduleNote,
  });

  final String title;
  final double savedAmount;
  final double targetAmount;
  final String? scheduleNote;
}

/// Explicit assumption displayed in the deterministic plan report.
class PlanAssumption {
  const PlanAssumption({required this.label, required this.value});

  final String label;
  final String value;
}

/// Visual bar comparison entry with a mandatory numeric/text equivalent.
class PlanBarItem {
  const PlanBarItem({
    required this.label,
    required this.amount,
    required this.percentHeight,
  });

  final String label;
  final double amount;
  final double percentHeight;
}

/// Actionable milestone row in the deterministic plan table.
class PlanStepRow {
  const PlanStepRow({
    required this.step,
    required this.amountLabel,
    required this.cadence,
  });

  final String step;
  final String amountLabel;
  final String cadence;
}

/// Generates self-contained HTML5 visual financial plan reports conforming
/// strictly to `HtmlResponseValidator` without calling any cloud LLM.
class SaraDeterministicPlanBuilder {
  const SaraDeterministicPlanBuilder._();

  static const HtmlEscape _escape = HtmlEscape(HtmlEscapeMode.element);

  static String buildFinalPlanHtml({
    required String title,
    required String currencyCode,
    required String currencySymbol,
    required String language,
    required List<PlanGoalSnapshot> goals,
    required List<PlanAssumption> assumptions,
    required List<PlanBarItem> chartBars,
    required List<PlanStepRow> actionSteps,
    required String summaryText,
    String? disclaimerText,
  }) {
    final safeLang = _safeLangCode(language);
    final isHinglish = language.trim().toLowerCase() == 'hinglish';
    final safeTitle = _escape.convert(title.trim().isEmpty ? 'Savings Plan' : title.trim());
    final safeSummary = _escape.convert(summaryText.trim());
    final safeDisclaimer = _escape.convert(
      disclaimerText?.trim().isNotEmpty == true
          ? disclaimerText!.trim()
          : (isHinglish
              ? 'GoalX mein sabhi records manually darj hote hain; koi automatic bank transfer nahi hota. Yeh report educational planning ke liye hai, regulated financial ya tax advice nahi.'
              : 'GoalX records financial activity manually and never connects to banks or transfers money automatically. This report is educational guidance based on your stated assumptions, not regulated financial or tax advice.'),
    );

    final bgCanvas = _hex(GoalXPalette.lightCanvas);
    final bgSurface = _hex(GoalXPalette.lightSurface);
    final bgMuted = _hex(GoalXPalette.lightSurfaceMuted);
    final border = _hex(GoalXPalette.lightBorder);
    final textPrimary = _hex(GoalXPalette.lightTextPrimary);
    final textSecondary = _hex(GoalXPalette.lightTextSecondary);
    final accent = _hex(GoalXPalette.lightAccent);
    final accentStrong = _hex(GoalXPalette.lightAccentStrong);
    final accentSurface = _hex(GoalXPalette.lightAccentSurface);
    final accentForeground = _hex(GoalXPalette.lightAccentForeground);

    final buffer = StringBuffer()
      ..writeln('<!doctype html>')
      ..writeln('<html lang="$safeLang">')
      ..writeln('<head>')
      ..writeln('  <meta charset="UTF-8">')
      ..writeln(
          '  <meta name="viewport" content="width=device-width, initial-scale=1.0">')
      ..writeln('  <title>$safeTitle</title>')
      ..writeln('  <style>')
      ..writeln(
          '    body { font-family: Montserrat, sans-serif; font-size: 15px; line-height: 1.5; color: $textPrimary; background-color: $bgCanvas; margin: 0; padding: 16px; }')
      ..writeln(
          '    .card { background-color: $bgSurface; border: 1px solid $border; border-radius: 16px; padding: 16px; margin-bottom: 14px; }')
      ..writeln(
          '    .badge { display: inline-block; background-color: $accentSurface; color: $accentForeground; border-radius: 8px; padding: 4px 10px; font-size: 12px; font-weight: 600; margin-bottom: 8px; }')
      ..writeln('    h1 { font-size: 21px; margin: 0 0 8px 0; color: $textPrimary; }')
      ..writeln('    h2 { font-size: 17px; margin: 0 0 10px 0; color: $textPrimary; }')
      ..writeln('    p { margin: 0 0 10px 0; color: $textSecondary; }')
      ..writeln(
          '    .chart { display: flex; align-items: flex-end; gap: 10px; height: 112px; padding: 10px; background-color: $bgMuted; border-radius: 12px; margin-bottom: 10px; }')
      ..writeln(
          '    .bar { flex: 1; background: linear-gradient(180deg, $accent, $accentStrong); color: $bgSurface; border-radius: 6px; text-align: center; padding: 6px 4px; font-size: 12px; font-weight: 600; box-sizing: border-box; overflow-wrap: anywhere; }')
      ..writeln('    table { border-collapse: collapse; width: 100%; table-layout: fixed; }')
      ..writeln(
          '    th { background-color: $bgMuted; color: $textPrimary; font-size: 13px; font-weight: 600; padding: 8px; text-align: left; border-bottom: 1px solid $border; }')
      ..writeln(
          '    td { padding: 8px; font-size: 13px; color: $textPrimary; border-bottom: 1px solid $border; overflow-wrap: anywhere; }')
      ..writeln('    ul { margin: 0; padding-left: 18px; color: $textSecondary; }')
      ..writeln('    li { margin-bottom: 6px; }')
      ..writeln('    .note { font-size: 12px; color: $textSecondary; }')
      ..writeln('  </style>')
      ..writeln('</head>')
      ..writeln('<body>')
      ..writeln('  <main>')
      ..writeln('    <header class="card">')
      ..writeln(
          '      <span class="badge">${_escape.convert(currencyCode)}</span>')
      ..writeln('      <h1>$safeTitle</h1>')
      ..writeln('      <p>$safeSummary</p>')
      ..writeln('    </header>');

    if (chartBars.isNotEmpty) {
      buffer
        ..writeln('    <section class="card">')
        ..writeln(
            '      <h2>${isHinglish ? 'Tulna aur Breakdown' : 'Visual Comparison'}</h2>')
        ..writeln('      <div class="chart" role="img" aria-label="Comparison chart">');
      for (final bar in chartBars) {
        final pct = bar.percentHeight.isFinite
            ? bar.percentHeight.clamp(12.0, 100.0).toStringAsFixed(0)
            : '20';
        buffer.writeln(
          '        <div class="bar" style="height: $pct%">${_escape.convert(bar.label)}</div>',
        );
      }
      buffer.writeln('      </div>');
      buffer.writeln('      <ul>');
      for (final bar in chartBars) {
        final amt = _formatMoney(currencySymbol, bar.amount);
        buffer.writeln(
          '        <li><strong>${_escape.convert(bar.label)}:</strong> ${_escape.convert(amt)}</li>',
        );
      }
      buffer.writeln('      </ul>');
      buffer.writeln('    </section>');
    }

    if (goals.isNotEmpty) {
      buffer
        ..writeln('    <section class="card">')
        ..writeln(
            '      <h2>${isHinglish ? 'GoalX Records Snapshot' : 'GoalX Goals Snapshot'}</h2>')
        ..writeln('      <table>')
        ..writeln(
            '        <thead><tr><th scope="col">${isHinglish ? 'Goal' : 'Goal'}</th><th scope="col">${isHinglish ? 'Saved' : 'Saved'}</th><th scope="col">${isHinglish ? 'Target' : 'Target'}</th></tr></thead>')
        ..writeln('        <tbody>');
      for (final goal in goals) {
        buffer.writeln(
          '          <tr><td>${_escape.convert(goal.title)}</td>'
          '<td>${_escape.convert(_formatMoney(currencySymbol, goal.savedAmount))}</td>'
          '<td>${_escape.convert(_formatMoney(currencySymbol, goal.targetAmount))}</td></tr>',
        );
      }
      buffer
        ..writeln('        </tbody>')
        ..writeln('      </table>')
        ..writeln('    </section>');
    }

    if (actionSteps.isNotEmpty) {
      buffer
        ..writeln('    <section class="card">')
        ..writeln(
            '      <h2>${isHinglish ? 'Agle Kadam' : 'Action Plan'}</h2>')
        ..writeln('      <table>')
        ..writeln(
            '        <thead><tr><th scope="col">Step</th><th scope="col">Amount</th><th scope="col">Schedule</th></tr></thead>')
        ..writeln('        <tbody>');
      for (final row in actionSteps) {
        buffer.writeln(
          '          <tr><td>${_escape.convert(row.step)}</td>'
          '<td>${_escape.convert(row.amountLabel)}</td>'
          '<td>${_escape.convert(row.cadence)}</td></tr>',
        );
      }
      buffer
        ..writeln('        </tbody>')
        ..writeln('      </table>')
        ..writeln('    </section>');
    }

    if (assumptions.isNotEmpty) {
      buffer
        ..writeln('    <section class="card">')
        ..writeln(
            '      <h2>${isHinglish ? 'Assumptions' : 'Explicit Assumptions'}</h2>')
        ..writeln('      <ul>');
      for (final item in assumptions) {
        buffer.writeln(
          '        <li><strong>${_escape.convert(item.label)}:</strong> ${_escape.convert(item.value)}</li>',
        );
      }
      buffer
        ..writeln('      </ul>')
        ..writeln('    </section>');
    }

    buffer
      ..writeln('    <footer class="card">')
      ..writeln('      <p class="note">$safeDisclaimer</p>')
      ..writeln('    </footer>')
      ..writeln('  </main>')
      ..writeln('</body>')
      ..writeln('</html>');

    return buffer.toString();
  }

  static String _safeLangCode(String raw) {
    final lower = raw.trim().toLowerCase();
    if (lower == 'hindi' || lower == 'hi') return 'hi';
    return 'en';
  }

  static String _hex(Color color) =>
      '#${color.toARGB32().toRadixString(16).padLeft(8, '0').substring(2)}';

  static String _formatMoney(String symbol, double value) {
    final clean = value.isFinite ? value : 0.0;
    return '$symbol${clean.toStringAsFixed(2)}';
  }
}
