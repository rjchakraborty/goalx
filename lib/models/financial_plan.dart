enum PlanType { retirement, emergency, investment, debt, fire, savings }

class FinancialPlan {
  final PlanType planType;
  final String title;
  final String summary;
  final Map<String, dynamic> keyMetrics;
  final Map<String, dynamic> projections;
  final List<String> recommendations;
  final List<PlanMilestone> timeline;
  final List<String> riskFactors;
  final Map<String, dynamic> charts;
  final DateTime createdAt;

  FinancialPlan({
    required this.planType,
    required this.title,
    required this.summary,
    this.keyMetrics = const {},
    this.projections = const {},
    this.recommendations = const [],
    this.timeline = const [],
    this.riskFactors = const [],
    this.charts = const {},
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  factory FinancialPlan.fromJson(Map<String, dynamic> json) => FinancialPlan(
        planType: PlanType.values.byName(json['plan_type']),
        title: json['title'],
        summary: json['summary'],
        keyMetrics: json['key_metrics'] ?? {},
        projections: json['projections'] ?? {},
        recommendations: List<String>.from(json['recommendations'] ?? []),
        timeline: json['timeline'] != null
            ? (json['timeline'] as List)
                .map((t) => PlanMilestone.fromJson(t))
                .toList()
            : [],
        riskFactors: List<String>.from(json['risk_factors'] ?? []),
        charts: json['charts'] ?? {},
        createdAt: json['created_at'] != null
            ? DateTime.parse(json['created_at'])
            : DateTime.now(),
      );

  Map<String, dynamic> toJson() => {
        'plan_type': planType.name,
        'title': title,
        'summary': summary,
        'key_metrics': keyMetrics,
        'projections': projections,
        'recommendations': recommendations,
        'timeline': timeline.map((t) => t.toJson()).toList(),
        'risk_factors': riskFactors,
        'charts': charts,
        'created_at': createdAt.toIso8601String(),
      };

  // Helper getters for common metrics
  double? get monthlyRetirementIncome =>
      projections['monthly_retirement_income']?.toDouble();
  double? get projectedCorpus =>
      projections['projected_retirement_corpus']?.toDouble();
  int? get yearsToGoal => projections['years_to_retirement']?.toInt();
  double? get requiredMonthlySavings =>
      projections['required_monthly_savings']?.toDouble();
  double? get emergencyFundAmount =>
      projections['emergency_fund_amount']?.toDouble();

  // Get formatted currency values
  String getFormattedCurrency(String key, {String symbol = '₹'}) {
    final value = projections[key];
    if (value == null) return 'N/A';

    if (value is num) {
      return '$symbol${value.toStringAsFixed(0)}';
    }
    return value.toString();
  }

  // Get percentage values
  String getPercentage(String key) {
    final value = projections[key];
    if (value == null) return 'N/A';

    if (value is num) {
      return '${value.toStringAsFixed(1)}%';
    }
    return value.toString();
  }
}

class PlanMilestone {
  final String milestone;
  final DateTime targetDate;
  final String requiredAction;
  final bool isCompleted;

  PlanMilestone({
    required this.milestone,
    required this.targetDate,
    required this.requiredAction,
    this.isCompleted = false,
  });

  factory PlanMilestone.fromJson(Map<String, dynamic> json) => PlanMilestone(
        milestone: json['milestone'],
        targetDate: DateTime.parse(json['target_date']),
        requiredAction: json['required_action'],
        isCompleted: json['is_completed'] ?? false,
      );

  Map<String, dynamic> toJson() => {
        'milestone': milestone,
        'target_date': targetDate.toIso8601String(),
        'required_action': requiredAction,
        'is_completed': isCompleted,
      };

  // Helper to check if milestone is overdue
  bool get isOverdue => !isCompleted && DateTime.now().isAfter(targetDate);

  // Helper to get days until target
  int get daysUntilTarget => targetDate.difference(DateTime.now()).inDays;
}

// Chart data structure for visualization
class ChartData {
  final String chartType; // line, bar, pie, etc.
  final String title;
  final String xAxisLabel;
  final String yAxisLabel;
  final List<DataPoint> dataPoints;

  ChartData({
    required this.chartType,
    required this.title,
    required this.xAxisLabel,
    required this.yAxisLabel,
    required this.dataPoints,
  });

  factory ChartData.fromJson(Map<String, dynamic> json) => ChartData(
        chartType: json['chart_type'],
        title: json['title'],
        xAxisLabel: json['x_axis'],
        yAxisLabel: json['y_axis'],
        dataPoints: (json['data_points'] as List)
            .map((d) => DataPoint.fromJson(d))
            .toList(),
      );

  Map<String, dynamic> toJson() => {
        'chart_type': chartType,
        'title': title,
        'x_axis': xAxisLabel,
        'y_axis': yAxisLabel,
        'data_points': dataPoints.map((d) => d.toJson()).toList(),
      };
}

class DataPoint {
  final dynamic x; // Can be number, string, or date
  final double y;
  final String? label;

  DataPoint({
    required this.x,
    required this.y,
    this.label,
  });

  factory DataPoint.fromJson(Map<String, dynamic> json) => DataPoint(
        x: json['x'],
        y: json['y'].toDouble(),
        label: json['label'],
      );

  Map<String, dynamic> toJson() => {
        'x': x,
        'y': y,
        if (label != null) 'label': label,
      };
}
