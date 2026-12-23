import 'dart:async';

import 'package:dropdown_button2/dropdown_button2.dart';
import 'package:flutter/material.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_navigation.dart';
import 'package:goal_x/screens/account_details_screen.dart';
import 'package:goal_x/screens/goal_creation_screen.dart';
import 'package:goal_x/screens/goal_details_screen.dart';
import 'package:goal_x/screens/goals_screen.dart';
import 'package:goal_x/screens/guided_setup_screen.dart';
import 'package:goal_x/screens/payday_split_screen.dart';
import 'package:goal_x/services/dashboard_insight_service.dart';
import 'package:goal_x/services/feature_flags_service.dart';
import 'package:goal_x/services/funnel_telemetry_service.dart';
import 'package:goal_x/services/goal_forecast_service.dart';
import 'package:goal_x/services/local_search_service.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/search_filter.dart';
import 'package:goal_x/utils/compact_amount_parser.dart';
import 'package:goal_x/services/goal_pulse_service.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/recurring_goal_service.dart';
import 'package:goal_x/storage/storage_manager.dart';
import 'package:goal_x/utils/datetime_utils.dart';
import 'package:goal_x/utils/responsive_utils.dart';
import 'package:goal_x/widgets/dashboard_insight_strip.dart';
import 'package:goal_x/widgets/empty_state_widget.dart';
import 'package:goal_x/widgets/goalx_avatar_art.dart';
import 'package:goal_x/widgets/goal_progress_readiness.dart';
import 'package:goal_x/widgets/search_filter_header.dart';
import 'package:goal_x/widgets/transaction_edit_dialog.dart';
import '../controllers/goal_controller.dart';
import '../controllers/transaction_controller.dart';
import '../controllers/user_profile_controller.dart';
import '../models/savings_goal.dart';
import '../models/account_transaction.dart';
import '../theme/design_tokens.dart';
import '../theme/text_style_manager.dart';
import 'package:fl_chart/fl_chart.dart';
import '../firebase/firebase_controller.dart';
import '../services/flow_diagnostics.dart';
import '../services/finance_owner_guard.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});
  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  final Rx<String> _selectedFilter = 'This Month'.obs;
  final List<String> _filters = [
    'This Month',
    'Last 3 Months',
    'Last 6 Months',
    'Last Year',
    'Custom'
  ];

  // Track selected months - Keep as RxList for reactivity
  final RxList<DateTime> _selectedMonths = <DateTime>[].obs;
  final RxList<DateTime> _availableMonths = <DateTime>[].obs;
  final RxBool _isLoading = true.obs;
  final RxInt _insightRefreshVersion = 0.obs;
  bool _isSearchActive = false;
  late Future<void> _initialDataLoading;

  // ScrollController for goals horizontal list
  final ScrollController _goalsScrollController = ScrollController();
  Worker? _goalAddedWorker;
  Worker? _authWorker;
  Worker? _transactionsWorker;
  bool _hasPendingTransactionChanges = false;
  String? _authIdentity;

  @override
  void initState() {
    super.initState();
    // Initialize the Future that loads data
    _initialDataLoading = _startInitialDataLoad();
    if (Get.isRegistered<FirebaseController>()) {
      final auth = FirebaseController.to;
      _authIdentity = _authKey(auth);
      _authWorker = ever(auth.firebaseUser, (_) {
        final identity = _authKey(auth);
        if (!mounted || identity == _authIdentity) return;
        _authIdentity = identity;
        setState(() {
          _initialDataLoading = _startInitialDataLoad();
        });
      });
    }

    _transactionsWorker = ever(TransactionController.to.transactions, (_) {
      _hasPendingTransactionChanges = true;
      _refreshChangedActivity();
    });

    // Listen for new goals added from anywhere (FAB, empty state, etc.)
    _goalAddedWorker = ever(GoalController.to.goalAddedCount, (_) {
      // Wait for the list to render with the new item then scroll
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_goalsScrollController.hasClients) {
          _goalsScrollController.animateTo(
            0,
            duration: const Duration(milliseconds: 400),
            curve: Curves.easeOut,
          );
        }
      });
    });
  }

  void _refreshChangedActivity() {
    if (!mounted || _isLoading.value || !_hasPendingTransactionChanges) return;
    _hasPendingTransactionChanges = false;
    // Refreshes may restore the previous ledger if another read fails. Project
    // the final list after loading settles, including late sync publications.
    _updateAvailableMonths();
    _groupCalculateNetAmount();
  }

  void _groupCalculateNetAmount() {
    // Get transactions based on selected months
    HomeController.to.transactions.value = _getFilteredTransactions();

    // Group transactions by date and calculate net amount.
    HomeController.to.dailyNet.clear();
    for (var tx in HomeController.to.transactions) {
      final date = DateTime(tx.date.year, tx.date.month, tx.date.day);
      final amount = (tx.type == 'credit' ? tx.amount : -tx.amount);
      HomeController.to.dailyNet[date] =
          (HomeController.to.dailyNet[date] ?? 0) + amount;
    }

    // Create sorted list of dates from grouped results
    HomeController.to.allDates.value = HomeController.to.dailyNet.keys.toList()
      ..sort();
  }

  Future<void> _startInitialDataLoad() {
    final load = _loadInitialData();
    // Auth refreshes can fail before FutureBuilder attaches on the next frame.
    // Observe completion now; the same future still delivers its error to the
    // existing dashboard error and retry UI.
    load.ignore();
    return load;
  }

  // New method to load initial data
  Future<void> _loadInitialData() async {
    final flow = FlowDiagnostics('dashboard.initial_load');
    _isLoading.value = true;
    try {
      await _waitForAuth(flow);
      await _fetchDashboardData(resetSelection: true);
      flow.event('ready');
    } catch (error, stackTrace) {
      flow.event('failed', error: error, stackTrace: stackTrace);
      rethrow;
    } finally {
      _isLoading.value = false;
      _refreshChangedActivity();
    }
  }

  String _authKey(FirebaseController auth) {
    final user = auth.firebaseUser.value;
    return '${user?.uid}:${user?.isAnonymous}';
  }

  Future<void> _waitForAuth(FlowDiagnostics flow) async {
    if (!Get.isRegistered<FirebaseController>()) return;
    final auth = FirebaseController.to;
    if (auth.isAuthOperationInProgress.value) flow.event('waiting_for_auth');
    await auth.waitForAuthCompletion();
    flow.event('auth_settled');
  }

  Future<void> _fetchDashboardData({required bool resetSelection}) async {
    final ownerEpoch = FinanceOwnerGuard.instance.sessionEpoch;
    final previousGoals = GoalController.to.goals.toList(growable: false);
    final previousDashboardGoals =
        GoalController.to.dashboardGoals.toList(growable: false);
    final previousTransactions =
        TransactionController.to.transactions.toList(growable: false);

    try {
      await Future.wait([
        GoalController.to.fetchGoals(),
        TransactionController.to.fetchTransactions(),
      ]);
    } catch (_) {
      // A refresh must not replace last-good UI with a partial result when one
      // of the independent reads fails.
      if (FinanceOwnerGuard.instance.sessionEpoch == ownerEpoch) {
        GoalController.to.goals.assignAll(previousGoals);
        GoalController.to.dashboardGoals.assignAll(previousDashboardGoals);
        TransactionController.to.transactions.assignAll(previousTransactions);
      }
      rethrow;
    }

    _updateAvailableMonths();
    if (resetSelection || _selectedMonths.isEmpty) {
      _updateSelectedMonthsFromFilter();
    } else {
      _groupCalculateNetAmount();
    }
  }

  Future<void> _refreshDashboard() async {
    if (_isLoading.value) return;
    final flow = FlowDiagnostics('dashboard.refresh');
    _isLoading.value = true;
    try {
      await _waitForAuth(flow);
      await _fetchDashboardData(resetSelection: false);
      flow.event('ready');
    } catch (error, stackTrace) {
      flow.event('failed', error: error, stackTrace: stackTrace);
      if (!mounted) return;
      CommonUtils.showCommonToast(
        'Could not refresh',
        'Showing your last saved data.',
      );
    } finally {
      _isLoading.value = false;
      _refreshChangedActivity();
    }
  }

  void _retryInitialLoad() {
    setState(() {
      _initialDataLoading = _startInitialDataLoad();
    });
  }

  void _setSearchActive(bool active) {
    if (!mounted || _isSearchActive == active) return;
    setState(() => _isSearchActive = active);
  }

  // Method to update available months
  void _updateAvailableMonths() {
    final months = _getAllAvailableMonths();
    // A selected period stays visible when its final record is removed.
    for (final selected in _selectedMonths) {
      if (!months.any((month) => _isSameYearMonth(month, selected))) {
        months.add(selected);
      }
    }
    months.sort((a, b) => b.compareTo(a));
    _availableMonths.value = months;
  }

  // Updated method to get all months in range from current to before first transaction
  List<DateTime> _getAllAvailableMonths() {
    final transactions = TransactionController.to.transactions;
    final now = DateTime.now();
    final currentMonth = DateTime(now.year, now.month, 1);

    // If no transactions, just return current month
    if (transactions.isEmpty) {
      return [currentMonth];
    }

    // Find earliest transaction date
    DateTime? earliestDate;
    for (var tx in transactions) {
      if (earliestDate == null || tx.date.isBefore(earliestDate)) {
        earliestDate = tx.date;
      }
    }

    // Go one month before earliest transaction month
    final firstMonth = DateTime(earliestDate!.year, earliestDate.month - 1, 1);

    // Generate all months from current month to one month before earliest transaction
    final List<DateTime> allMonths = [];
    DateTime month = currentMonth;

    // Add all months in range (starting from current month going backwards)
    while (month.isAfter(firstMonth) || _isSameYearMonth(month, firstMonth)) {
      allMonths.add(month);
      // Go to previous month
      if (month.month == 1) {
        month = DateTime(month.year - 1, 12, 1);
      } else {
        month = DateTime(month.year, month.month - 1, 1);
      }
    }

    return allMonths;
  }

  // Helper to check if two dates have the same year and month
  bool _isSameYearMonth(DateTime a, DateTime b) {
    return a.year == b.year && a.month == b.month;
  }

  // Helper to check if two dates are the same month and year (alias for consistency)
  bool _isSameMonth(DateTime a, DateTime b) {
    return _isSameYearMonth(a, b);
  }

  // Update selected months based on the current filter - Fixed for reactivity
  void _updateSelectedMonthsFromFilter() {
    final now = DateTime.now();
    int monthsToShow;

    switch (_selectedFilter.value) {
      case 'Last 3 Months':
        monthsToShow = 3;
        break;
      case 'Last 6 Months':
        monthsToShow = 6;
        break;
      case 'Last Year':
        monthsToShow = 12;
        break;
      case 'This Month':
        monthsToShow = 1;
        break;
      case 'Custom':
        // Don't modify selected months when filter is Custom
        return;
      default:
        monthsToShow = 1;
    }

    // Create a new list to replace the current one for better reactivity
    final List<DateTime> newSelectedMonths = [];

    // Add the specified number of months
    for (int i = 0; i < monthsToShow; i++) {
      // Calculate month by subtracting from current month
      final month = DateTime(now.year, now.month - i, 1);
      newSelectedMonths.add(month);
    }

    // Replace the current list all at once for better reactivity
    _selectedMonths.value = newSelectedMonths;
    _groupCalculateNetAmount();
  }

  // Update filter based on selected months - Fixed for reactivity
  void _updateFilterFromSelectedMonths() {
    if (_selectedMonths.isEmpty) {
      _selectedFilter.value = 'This Month';
      _updateSelectedMonthsFromFilter();
      return;
    }

    final now = DateTime.now();
    final thisMonth = DateTime(now.year, now.month, 1);

    // Check if selected months match any predefined filter
    if (_selectedMonths.length == 1 &&
        _isSameMonth(_selectedMonths[0], thisMonth)) {
      _selectedFilter.value = 'This Month';
    } else if (_selectedMonths.length == 3 && _areLastNMonthsSelected(3)) {
      _selectedFilter.value = 'Last 3 Months';
    } else if (_selectedMonths.length == 6 && _areLastNMonthsSelected(6)) {
      _selectedFilter.value = 'Last 6 Months';
    } else if (_selectedMonths.length == 12 && _areLastNMonthsSelected(12)) {
      _selectedFilter.value = 'Last Year';
    } else {
      _selectedFilter.value = 'Custom';
    }
  }

  // Check if the selected months represent the last N months
  bool _areLastNMonthsSelected(int n) {
    final now = DateTime.now();
    for (int i = 0; i < n; i++) {
      final month = DateTime(now.year, now.month - i, 1);
      if (!_selectedMonths.any((m) => _isSameMonth(m, month))) {
        return false;
      }
    }
    return true;
  }

  // Filter transactions based on selected months
  List<AccountTransaction> _getFilteredTransactions() {
    if (_selectedMonths.isEmpty) {
      return [];
    }

    return TransactionController.to.transactions.where((tx) {
      // Convert transaction date to first day of its month
      final txMonth = DateTime(tx.date.year, tx.date.month, 1);

      // Check if transaction's month is in selected months
      return _selectedMonths
          .any((selectedMonth) => _isSameMonth(selectedMonth, txMonth));
    }).toList();
  }

  // Build the filter dropdown above the graph - Fixed for reactivity
  Widget _buildFilterOptions() {
    // Get theme-aware colors
    final bgColor = Theme.of(context).colorScheme.surface;
    final borderColor = Theme.of(context).colorScheme.outline;
    final iconColor = Theme.of(context).colorScheme.onSurface;

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8.0),
      alignment: Alignment.center,
      child: Obx(() => DropdownButtonHideUnderline(
            child: DropdownButton2<String>(
              isExpanded: true,
              hint: Row(
                children: [
                  Icon(
                    Icons.filter_list_rounded,
                    size: 16,
                    color: iconColor,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      _selectedFilter.value,
                      style: TextStyleManager.bodyStyle(context),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              items: _filters
                  .map((filter) => DropdownMenuItem<String>(
                        value: filter,
                        child: Text(
                          filter,
                          style: TextStyleManager.bodyStyle(context),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ))
                  .toList(),
              value: _selectedFilter.value,
              onChanged: (value) {
                if (value != null && value != _selectedFilter.value) {
                  _selectedFilter.value = value;
                  if (value != 'Custom') {
                    // Update selected months based on filter with immediate UI refresh
                    _updateSelectedMonthsFromFilter();
                  }
                }
              },
              buttonStyleData: ButtonStyleData(
                height: DesignTokens.minTouchTarget,
                padding: const EdgeInsets.only(left: 14, right: 14),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(15),
                  border: Border.all(color: borderColor),
                  color: bgColor,
                ),
                elevation: 0,
              ),
              iconStyleData: IconStyleData(
                icon: const Icon(Icons.arrow_forward_ios_outlined),
                iconSize: 14,
                iconEnabledColor: iconColor,
                iconDisabledColor: iconColor.withValues(alpha: 0.5),
              ),
              dropdownStyleData: DropdownStyleData(
                maxHeight: 200,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  color: bgColor,
                ),
                offset: const Offset(2, -2),
                scrollbarTheme: ScrollbarThemeData(
                  radius: const Radius.circular(40),
                  thickness: WidgetStateProperty.all(6),
                  thumbVisibility: WidgetStateProperty.all(true),
                ),
              ),
              menuItemStyleData: const MenuItemStyleData(
                height: DesignTokens.minTouchTarget,
                padding: EdgeInsets.only(left: 14, right: 14),
              ),
            ),
          )),
    );
  }

  // Build month selection row with all available months - Improved visual design with color tints
  Widget _buildMonthSelector() {
    return Obx(() {
      // If still loading, show a loading indicator
      if (_isLoading.value) {
        return SizedBox(
          height: DesignTokens.minTouchTarget,
          child: Center(
            child: CircularProgressIndicator(
              valueColor: AlwaysStoppedAnimation<Color>(
                Theme.of(context).brightness == Brightness.dark
                    ? Colors.lightBlue[300]!
                    : Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
        );
      }

      // Get theme-aware colors
      final textColor = Theme.of(context).colorScheme.onSurface;
      final primaryColor = Theme.of(context).colorScheme.secondary;
      final selectedBgColor = Theme.of(context).colorScheme.secondaryContainer;
      final selectedBorderColor = Theme.of(context).colorScheme.secondary;

      return SizedBox(
        height: DesignTokens.minTouchTarget,
        child: _availableMonths.isEmpty
            ? Center(
                child: Text(
                'No transaction months available',
                style: TextStyle(color: textColor),
              ))
            : ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: _availableMonths.length,
                itemBuilder: (context, index) {
                  final month = _availableMonths[index];
                  final monthName = DateTimeUtils.formatMonth(month);

                  // Need to observe selectedMonths changes
                  return Obx(() {
                    // Check if this month is selected
                    final isSelected =
                        _selectedMonths.any((m) => _isSameMonth(m, month));

                    // Check if this month has any transactions
                    final hasTransactions = TransactionController
                        .to.transactions
                        .any((tx) => _isSameMonth(
                            DateTime(tx.date.year, tx.date.month, 1), month));

                    // Define colors based on selection state and transaction presence
                    final monthTextColor = isSelected
                        ? primaryColor // Primary color for selected months
                        : (hasTransactions
                            ? textColor // Normal text color for months with transactions
                            : textColor.withValues(
                                alpha:
                                    0.5)); // Grey for months without transactions

                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      child: Semantics(
                        label: '$monthName month filter',
                        button: true,
                        selected: isSelected,
                        child: ExcludeSemantics(
                          child: InkWell(
                            borderRadius: BorderRadius.circular(15),
                            onTap: () {
                              // Use a temporary list for modification
                              final updatedMonths = _selectedMonths.toList();

                              // Toggle selection of this month
                              if (isSelected) {
                                updatedMonths
                                    .removeWhere((m) => _isSameMonth(m, month));
                              } else {
                                updatedMonths.add(month);
                              }

                              // If no months selected, default to current month
                              if (updatedMonths.isEmpty) {
                                updatedMonths.add(DateTime(DateTime.now().year,
                                    DateTime.now().month, 1));
                              }

                              // Sort selected months (newest to oldest)
                              updatedMonths.sort((a, b) => b.compareTo(a));

                              // Update the observable list at once for better reactivity
                              _selectedMonths.value = updatedMonths;

                              // Update filter based on selected months
                              _updateFilterFromSelectedMonths();
                              _groupCalculateNetAmount();
                            },
                            child: Container(
                              constraints: const BoxConstraints(
                                minHeight: DesignTokens.minTouchTarget,
                              ),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 12),
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? selectedBgColor
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(15),
                                border: isSelected
                                    ? Border.all(
                                        color: selectedBorderColor, width: 1)
                                    : null,
                              ),
                              alignment: Alignment.center,
                              child: Text(
                                monthName,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: isSelected
                                      ? FontWeight.bold
                                      : FontWeight.normal,
                                  color: monthTextColor,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  });
                },
              ),
      );
    });
  }

  // Build the transaction chart - shows net amount (credit - debit) per day
  Widget _buildTransactionChart() {
    return Obx(() {
      if (HomeController.to.allDates.isEmpty) {
        return Center(
          child: SizedBox(
            height: 200,
            child: EmptyStateWidget(
              title: 'No Transaction Data',
              artwork: EmptyStateArtwork.transactions,
              message: 'Add transactions to see your financial activity chart.',
              icon: Icons.show_chart_rounded,
              showQuote: false,
              iconSize: 40,
            ),
          ),
        );
      }

      // Create spot data for the line chart
      final averageSpots = HomeController.to.allDates
          .map((date) => FlSpot(date.millisecondsSinceEpoch.toDouble(),
              HomeController.to.dailyNet[date]!))
          .toList();

      // Get theme-aware colors for the chart
      final colorScheme = Theme.of(context).colorScheme;
      final lineColor = colorScheme.secondary;
      final dotColor = colorScheme.secondary;
      final gridColor = colorScheme.outlineVariant.withValues(alpha: 0.45);
      final netChange = HomeController.to.dailyNet.values
          .fold<double>(0, (sum, amount) => sum + amount);
      final currency = HomeController.to.selectedCurrency.value?.symbol ?? '₹';
      final direction = netChange > 0
          ? 'increase'
          : netChange < 0
              ? 'decrease'
              : 'no net change';
      final chartLabel = 'Financial activity for ${_selectedFilter.value}. '
          '${HomeController.to.allDates.length} days with activity, '
          '$direction of $currency${netChange.abs().toStringAsFixed(2)}.';

      return LayoutBuilder(
        builder: (context, constraints) => SizedBox(
          height: (constraints.maxWidth / 1.70)
              .clamp(0.0, DesignTokens.dashboardChartMaxHeight),
          width: double.infinity,
          child: Padding(
            padding:
                const EdgeInsets.only(right: 24, left: 12, top: 16, bottom: 12),
            child: Semantics(
              image: true,
              label: chartLabel,
              child: ExcludeSemantics(
                child: LineChart(
                  LineChartData(
                    backgroundColor: colorScheme.surface,
                    gridData: FlGridData(
                      show: true,
                      drawVerticalLine: false,
                      getDrawingHorizontalLine: (value) {
                        return FlLine(
                          color: gridColor,
                          strokeWidth: 0.5,
                        );
                      },
                    ),
                    titlesData: FlTitlesData(
                      leftTitles: const AxisTitles(
                          sideTitles: SideTitles(showTitles: false)),
                      rightTitles: const AxisTitles(
                          sideTitles: SideTitles(showTitles: false)),
                      topTitles: const AxisTitles(
                          sideTitles: SideTitles(showTitles: false)),
                      bottomTitles: AxisTitles(
                        sideTitles: SideTitles(
                          showTitles: false,
                          /*  getTitlesWidget: (value, meta) {
                      final date = DateTime.fromMillisecondsSinceEpoch(value.toInt());
                      return HomeController.to.allDates.indexOf(DateTime(date.year, date.month, date.day)) % 2 == 0
                          ? Padding(
                              padding: const EdgeInsets.only(top: 8.0),
                              child: Text(
                                DateTimeUtils.formatShortDate(date),
                                style: TextStyle(
                                  color: textColor,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w400,
                                ),
                              ),
                            )
                          : const SizedBox();
                    }, */
                        ),
                      ),
                    ),
                    borderData: FlBorderData(show: false),
                    lineBarsData: [
                      LineChartBarData(
                        spots: averageSpots,
                        isCurved: true,
                        color: lineColor,
                        barWidth: 3,
                        isStrokeCapRound: true,
                        dotData: FlDotData(
                          show: true,
                          getDotPainter: (spot, percent, bar, index) {
                            return FlDotCirclePainter(
                              radius: 3,
                              color: dotColor,
                              strokeColor: colorScheme.surface,
                              strokeWidth: 2,
                            );
                          },
                        ),
                        // Keep the restrained accent on the series itself instead
                        // of adding a large opaque fill below financial data.
                        belowBarData: BarAreaData(show: false),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    });
  }

  // New helper: decide if the goal is on track.
  bool isGoalOnTrack(SavingsGoal goal, double savedAmount) {
    final today = DateTime.now();
    if (goal.targetDate == null || goal.targetDate!.isBefore(today)) {
      return false;
    }
    // Preserve the existing projection used by the Goals list.
    final savingRate = savedAmount / 30;
    final remainingDays = goal.targetDate!.difference(today).inDays;
    final projectedSaving = savingRate * remainingDays;
    return (savedAmount + projectedSaving) >= goal.targetAmount;
  }

  Widget _buildGoalCard(
    BuildContext context,
    SavingsGoal goal, {
    bool useAccessibleLayout = false,
    double? compactWidth,
  }) {
    if (goal.isRecurring) {
      return _buildRecurringGoalCard(
        context,
        goal,
        useAccessibleLayout: useAccessibleLayout,
        compactWidth: compactWidth,
      );
    }
    // The rail builds lazily, outside its parent's reactive dependency scope.
    return Obx(() {
      final readiness = GoalProgressReadiness.forGoal(goal.uuid);
      return _buildOneTimeGoalCard(
        context,
        goal,
        readiness: readiness,
        useAccessibleLayout: useAccessibleLayout,
        compactWidth: compactWidth,
      );
    });
  }

  Widget _buildOneTimeGoalCard(
    BuildContext context,
    SavingsGoal goal, {
    required GoalProgressReadiness readiness,
    required bool useAccessibleLayout,
    double? compactWidth,
  }) {
    // Calculate total saved for this goal using UUID instead of ID
    final savedAmount = TransactionController.to.transactions
        .where((tx) => tx.goalUuid == goal.uuid)
        .fold(
            0.0,
            (prev, tx) =>
                // FIX: Account for both credit and debit transactions properly
                prev + (tx.type == 'credit' ? tx.amount : -tx.amount));

    // Calculate progress safely
    final progress = (goal.targetAmount > 0)
        ? (savedAmount / goal.targetAmount).clamp(0.0, 1.0)
        : 0.0;
    final percentage = (progress * 100).toStringAsFixed(0);
    final onTrack = isGoalOnTrack(goal, savedAmount);

    // Theme-aware colors
    final progressColor = Theme.of(context).colorScheme.secondary;
    final onTrackColor = onTrack ? Colors.green : Colors.red;

    // In dark mode, make colors brighter for better visibility
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final actualTrackColor = isDarkMode
        ? (onTrack ? Colors.green.shade400 : Colors.red.shade400)
        : onTrackColor;

    return Card(
      // Elevation and shape are handled by CardTheme.
      child: InkWell(
        borderRadius: BorderRadius.circular(DesignTokens.cardRadius),
        onTap: () => Get.to(() => GoalDetailsScreen(goal: goal)),
        child: Container(
          key: ValueKey('dashboard-goal-${goal.uuid}'),
          width: useAccessibleLayout ? double.infinity : (compactWidth ?? 250),
          padding: const EdgeInsets.all(16.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                goal.title ?? 'Unnamed Goal',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                semanticsLabel: goal.title ?? 'Unnamed Goal',
                style: TextStyleManager.titleStyle(context),
              ),

              // Display due date if available
              if (goal.targetDate != null)
                Text(
                  'Due: ${DateTimeUtils.getRemainingDaysMessage(goal.targetDate!)}',
                  style: TextStyleManager.captionStyle(context),
                ),

              if (useAccessibleLayout)
                const SizedBox(height: 16)
              else
                const Spacer(),

              if (readiness.needsQualification)
                GoalProgressSyncNotice(
                  readiness: readiness,
                  savedAmount:
                      '${HomeController.to.selectedCurrency.value?.symbol} ${savedAmount.toStringAsFixed(2)}',
                  targetAmount:
                      'Target: ${HomeController.to.selectedCurrency.value?.symbol} ${goal.targetAmount.toStringAsFixed(2)}',
                )
              else ...[
                // Row with saved amount (with arrow) and target with percentage
                Obx(() {
                  final currency =
                      HomeController.to.selectedCurrency.value?.symbol;
                  // Compact rail cards always stack money values. Currency
                  // symbols, grouping, and percentages vary enough that a
                  // one-line split can overflow even when the card is wide.
                  final stackAmounts =
                      useAccessibleLayout || compactWidth != null;
                  final savedAmountLabel = Semantics(
                    container: true,
                    label: 'Goal status: ${onTrack ? 'On track' : 'Review'}',
                    child: Row(
                      children: [
                        Container(
                          width: 5,
                          height: 5,
                          decoration: BoxDecoration(
                            color: actualTrackColor,
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: actualTrackColor.withValues(alpha: 0.5),
                                spreadRadius: 1,
                                blurRadius: 3,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 5),
                        if (stackAmounts)
                          Flexible(
                            child: Text(
                              '$currency ${savedAmount.toStringAsFixed(2)}',
                              style: TextStyleManager.captionStyle(context),
                            ),
                          )
                        else
                          Text(
                            '$currency ${savedAmount.toStringAsFixed(2)}',
                            style: TextStyleManager.captionStyle(context),
                          ),
                      ],
                    ),
                  );
                  final targetAmountLabel = Text(
                    '$currency ${goal.targetAmount.toStringAsFixed(2)} ($percentage%)',
                    style: TextStyleManager.captionStyle(context),
                  );

                  if (stackAmounts) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        savedAmountLabel,
                        const SizedBox(height: 4),
                        Align(
                          alignment: Alignment.centerRight,
                          child: targetAmountLabel,
                        ),
                      ],
                    );
                  }

                  return Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [savedAmountLabel, targetAmountLabel],
                  );
                }),

                const SizedBox(height: 4),

                // Progress indicator with theme-aware colors
                LinearProgressIndicator(
                  value: progress,
                  backgroundColor: progressColor.withValues(alpha: 0.2),
                  valueColor: AlwaysStoppedAnimation<Color>(progressColor),
                ),
                Obx(() {
                  StorageManager.rhythmRevision.value;
                  if (!GoalXFeatureFlags.isEnabled(
                          GoalXFeatureFlag.forecastLayer) ||
                      !StorageManager().isDashboardForecastEnabled()) {
                    return const SizedBox.shrink();
                  }
                  return _buildCardForecastChip(
                    context,
                    goal,
                    savedAmount,
                  );
                }),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCardForecastChip(
    BuildContext context,
    SavingsGoal goal,
    double cashTruthSaved,
  ) {
    final storage = StorageManager();
    final accounts = Get.isRegistered<AccountController>()
        ? AccountController.to.accounts.toList(growable: false)
        : const <Account>[];
    final transactions =
        TransactionController.to.transactions.toList(growable: false);
    final forecast = GoalForecastService.projectGoal(
      goal: goal,
      cashTruthSaved: cashTruthSaved,
      accounts: accounts,
      transactions: transactions,
      now: DateTime.now(),
      returnPercentOverride: storage.getGoalForecastReturnOverride(goal.uuid),
      inflationPercentOverride:
          storage.getGoalForecastInflationOverride(goal.uuid),
      defaultInflationPercent: storage.getDefaultInflationPercent(),
    );
    final symbol = HomeController.to.selectedCurrency.value?.symbol ?? '₹';
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: colorScheme.primary.withValues(alpha: 0.45),
          ),
        ),
        child: Text(
          'Forecast: $symbol${CompactAmountParser.format(forecast.projectedCorpusAtTarget)} · ${forecast.assumedReturnPercent.toStringAsFixed(1)}% est. p.a.',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyleManager.captionStyle(context).copyWith(
            fontSize: 11,
            color: colorScheme.primary,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget _buildRecurringGoalCard(
    BuildContext context,
    SavingsGoal goal, {
    required bool useAccessibleLayout,
    double? compactWidth,
  }) {
    final theme = Theme.of(context);
    final currency = HomeController.to.selectedCurrency.value?.symbol ?? '₹';
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(DesignTokens.cardRadius),
        onTap: () => Get.to(() => GoalDetailsScreen(goal: goal)),
        child: Container(
          key: ValueKey('dashboard-recurring-goal-${goal.uuid}'),
          width: useAccessibleLayout ? double.infinity : (compactWidth ?? 250),
          padding: const EdgeInsets.all(16),
          child: FutureBuilder<RecurringGoalSnapshot?>(
            future: RecurringGoalService.to.snapshot(goal),
            builder: (context, state) {
              final snapshot = state.data;
              if (state.connectionState == ConnectionState.waiting &&
                  snapshot == null) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      goal.title ?? 'Unnamed Goal',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyleManager.titleStyle(context),
                    ),
                    if (useAccessibleLayout)
                      const SizedBox(height: 8)
                    else
                      const Spacer(),
                    const LinearProgressIndicator(),
                  ],
                );
              }
              if (snapshot == null) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      goal.title ?? 'Unnamed Goal',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyleManager.titleStyle(context),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Review recurring schedule',
                      style: TextStyleManager.captionStyle(context)
                          .copyWith(color: theme.colorScheme.error),
                    ),
                  ],
                );
              }
              final progress = snapshot.targetAmount <= 0
                  ? 0.0
                  : (snapshot.recordedAmount / snapshot.targetAmount)
                      .clamp(0.0, 1.0);
              final needsAttention = snapshot.status.name == 'overdue';
              final met = snapshot.funded || snapshot.fulfilled;
              final color = needsAttention
                  ? theme.colorScheme.error
                  : met
                      ? Colors.green.shade700
                      : theme.colorScheme.secondary;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          goal.title ?? 'Unnamed Goal',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyleManager.titleStyle(context),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(
                        goal.isRecurringObligation
                            ? Icons.event_repeat_rounded
                            : Icons.savings_outlined,
                        size: 18,
                        color: theme.colorScheme.secondary,
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '${GoalScheduleService.frequencyLabel(goal.resolvedRecurrenceFrequency, interval: goal.recurrenceInterval)} · '
                    '${needsAttention ? 'Overdue' : DateTimeUtils.getRemainingDaysMessage(snapshot.window.dueDate)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyleManager.captionStyle(context).copyWith(
                      color: needsAttention ? color : null,
                    ),
                  ),
                  if (useAccessibleLayout)
                    const SizedBox(height: 16)
                  else
                    const Spacer(),
                  Text(
                    '$currency ${snapshot.recordedAmount.toStringAsFixed(0)} of '
                    '$currency ${snapshot.targetAmount.toStringAsFixed(0)} this cycle',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyleManager.captionStyle(context).copyWith(
                      fontWeight: FontWeight.w600,
                      color: color,
                    ),
                  ),
                  const SizedBox(height: 6),
                  LinearProgressIndicator(
                    value: progress,
                    backgroundColor: color.withValues(alpha: 0.18),
                    valueColor: AlwaysStoppedAnimation<Color>(color),
                  ),
                  Obx(() {
                    StorageManager.rhythmRevision.value;
                    if (!GoalXFeatureFlags.isEnabled(
                            GoalXFeatureFlag.forecastLayer) ||
                        !StorageManager().isDashboardForecastEnabled()) {
                      return const SizedBox.shrink();
                    }
                    return _buildCardForecastChip(
                      context,
                      goal,
                      snapshot.lifetimeNetContributions,
                    );
                  }),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildGoalPulseDashboardCard(BuildContext context, SavingsGoal goal) {
    // The Pulse section builds eagerly inside Obx, including readiness changes
    // that arrive without a transaction-list publication.
    final readiness = GoalProgressReadiness.forGoal(goal.uuid);
    final pulse = GoalPulseService.calculate(
      goal: goal,
      transactions: TransactionController.to.transactions,
      now: DateTime.now(),
    );
    final currency = HomeController.to.selectedCurrency.value?.symbol ?? '₹';
    final theme = Theme.of(context);

    return Card(
      key: ValueKey('goal-pulse-dashboard-${goal.uuid}'),
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(DesignTokens.cardRadius),
        onTap: () => Get.to(() => GoalDetailsScreen(goal: goal)),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.track_changes_rounded,
                      size: 20, color: theme.colorScheme.secondary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      goal.title ?? 'Goal',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      semanticsLabel: goal.title ?? 'Goal',
                      style: TextStyleManager.bodyStyle(context).copyWith(
                        color: theme.colorScheme.onSurface,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.secondaryContainer,
                      borderRadius:
                          BorderRadius.circular(DesignTokens.radiusFull),
                    ),
                    child: Text(
                      'Goal Pulse',
                      style: TextStyleManager.captionStyle(context).copyWith(
                        color: theme.colorScheme.onSecondaryContainer,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (readiness.needsQualification) ...[
                if (readiness.hasSavedRecords) ...[
                  Text(
                    '$currency ${pulse.currentMonthActual.toStringAsFixed(2)} '
                    'recorded this month on this device',
                    style: TextStyleManager.bodyStyle(context).copyWith(
                      color: theme.colorScheme.onSurface,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                ],
                Text(
                  '$currency ${(goal.monthlyCommitment ?? 0).toStringAsFixed(2)} '
                  'planned monthly rhythm',
                  style: TextStyleManager.bodyStyle(context).copyWith(
                    color: theme.colorScheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  readiness.message,
                  style: TextStyleManager.captionStyle(context).copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ] else ...[
                Text(
                  '$currency ${pulse.currentMonthActual.toStringAsFixed(2)} recorded of '
                  '$currency ${pulse.monthTarget.toStringAsFixed(2)} this month',
                  style: TextStyleManager.bodyStyle(context).copyWith(
                    color: theme.colorScheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  pulse.achieved
                      ? 'Monthly rhythm met. Your ledger confirms it.'
                      : '$currency ${pulse.gap.toStringAsFixed(2)} left — adjust the rhythm if this month changed.',
                  style: TextStyleManager.captionStyle(context).copyWith(
                    color: pulse.achieved
                        ? theme.colorScheme.onSurface
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => Get.to(
                    () => GoalDetailsScreen(
                      goal: goal,
                      startRecordSavingOnOpen: true,
                    ),
                  ),
                  icon: const Icon(Icons.savings_outlined, size: 18),
                  label: const Text('Record saving'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTransactionTile(BuildContext context, AccountTransaction tx) {
    // Theme-aware colors for the transaction
    final creditColor = Colors.green.shade700;
    final debitColor = Colors.red.shade700;

    // In dark mode, make colors brighter for better visibility
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final txColor = tx.type == 'credit'
        ? (isDarkMode ? Colors.green.shade400 : creditColor)
        : (isDarkMode ? Colors.red.shade400 : debitColor);

    final iconBgColor = tx.type == 'credit'
        ? txColor.withValues(alpha: 0.15)
        : txColor.withValues(alpha: 0.15);
    final useAccessibleLayout = _usesAccessibleGoalLayout(context);

    final iconBadge = Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: iconBgColor,
        shape: BoxShape.circle,
      ),
      child: Icon(
        tx.type == 'credit'
            ? Icons.arrow_upward_rounded
            : Icons.arrow_downward_rounded,
        color: txColor,
        size: 20,
      ),
    );
    final transactionDetails = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          tx.accountName ?? 'Unknown Account',
          style: TextStyleManager.bodyStyle(context).copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          DateTimeUtils.formatFriendlyDateTime(tx.date),
          style: TextStyleManager.captionStyle(context).copyWith(
            fontSize: 12,
          ),
        ),
      ],
    );
    Future<void> openTransactionEditor() async {
      await Get.bottomSheet(
        TransactionEditDialog(transaction: tx),
        isScrollControlled: true,
        ignoreSafeArea: false,
      );
    }

    return Obx(() {
      final currencySymbol =
          HomeController.to.selectedCurrency.value?.symbol ?? '\$';
      final amountText =
          '${tx.type == 'credit' ? '+' : '-'}$currencySymbol${tx.amount.toStringAsFixed(2)}';
      final amountLabel = Text(
        amountText,
        style: TextStyleManager.bodyStyle(context).copyWith(
          color: txColor,
          fontWeight: FontWeight.w600,
          fontSize: 15,
        ),
      );

      return Semantics(
        container: true,
        button: true,
        label: [
          tx.accountName ?? 'Unknown Account',
          DateTimeUtils.formatFriendlyDateTime(tx.date),
          amountText,
        ].join('\n'),
        onTap: openTransactionEditor,
        child: ExcludeSemantics(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Card(
              child: InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: openTransactionEditor,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: useAccessibleLayout
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                iconBadge,
                                const SizedBox(width: 12),
                                Expanded(child: transactionDetails),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Align(
                              alignment: Alignment.centerRight,
                              child: amountLabel,
                            ),
                          ],
                        )
                      : Row(
                          children: [
                            iconBadge,
                            const SizedBox(width: 12),
                            Expanded(child: transactionDetails),
                            const SizedBox(width: 8),
                            amountLabel,
                          ],
                        ),
                ),
              ),
            ),
          ),
        ),
      );
    });
  }

  /// Navigate to goal creation (scroll is handled reactively via ever() on goalAddedCount)
  Future<void> _navigateToGoalCreation() async {
    await Get.to(() => GoalCreationScreen(key: UniqueKey()));
  }

  // New widget for empty goals section
  Widget _buildEmptyGoalsSection({required bool hasSavedGoals}) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Center(
        child: Card(
          // Elevation handled by theme
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                EmptyStateWidget(
                  icon: Icons.track_changes_outlined,
                  title: hasSavedGoals ? 'All goals completed' : 'No Goals Yet',
                  artwork: hasSavedGoals
                      ? EmptyStateArtwork.completed
                      : EmptyStateArtwork.goals,
                  animateArtwork: !hasSavedGoals &&
                      Get.isRegistered<UserProfileController>() &&
                      UserProfileController.to.initialFinancePresentationState ==
                          InitialFinanceSyncState.idle,
                  message: hasSavedGoals
                      ? 'View your saved goals or create a new one.'
                      : 'Create a goal to start tracking your progress',
                  actionLabel: hasSavedGoals ? 'View Goals' : 'Create Goal',
                  onActionPressed: hasSavedGoals
                      ? () => Get.to(() => const GoalsScreen())
                      : () => _navigateToGoalCreation(),
                  iconSize: 32.0,
                  showQuote: false,
                  compactMode:
                      true, // Enable compact mode for the fixed height container
                ),
                if (!hasSavedGoals &&
                    GoalXFeatureFlags.isEnabled(GoalXFeatureFlag.guidedSetup))
                  Padding(
                    padding: const EdgeInsets.only(top: DesignTokens.spacingS),
                    child: TextButton.icon(
                      key: const ValueKey('dashboard-quick-setup-button'),
                      onPressed: () async {
                        await Get.to(() => const GuidedSetupScreen());
                        if (mounted) _insightRefreshVersion.value++;
                      },
                      icon: const Icon(Icons.bolt_outlined, size: 18),
                      label: const Text('Quick 60-second setup'),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // New widget for empty transactions section
  Widget _buildEmptyTransactionsSection() {
    return Container(
      padding: const EdgeInsets.all(16),
      child: Center(
        child: Column(
          children: [
            const GoalXAvatarArt(
                mood: GoalXAvatarMood.attentive, size: Size(72, 48)),
            const SizedBox(height: 12),
            Text('No Transactions Yet',
                style: TextStyleManager.titleStyle(context)),
            const SizedBox(height: 8),
            Text(
              'Transactions will appear here once you add them to your goals or accounts.',
              style: TextStyleManager.bodyStyle(context),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 50),
          ],
        ),
      ),
    );
  }

  Widget _buildInitialFinanceSyncState(String item) {
    final state = UserProfileController.to.initialFinanceSyncState.value;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (state == InitialFinanceSyncState.pending)
              const CircularProgressIndicator()
            else
              const Icon(Icons.cloud_off_rounded, size: 40),
            const SizedBox(height: 12),
            Text(
              state == InitialFinanceSyncState.pending
                  ? 'Syncing saved $item…'
                  : 'Saved $item could not sync.',
              textAlign: TextAlign.center,
            ),
            if (state == InitialFinanceSyncState.failed) ...[
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: () =>
                    UserProfileController.to.retryInitialFinanceSync(),
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Retry sync'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // Add this helper method to check if we have enough data
  bool _hasSufficientTransactionData() {
    // Base visibility on the complete ledger, not the current filter. Otherwise
    // selecting a sparse month hides the controls needed to change it back.
    final uniqueTransactionDays = TransactionController.to.transactions
        .map((tx) => DateTime(tx.date.year, tx.date.month, tx.date.day))
        .toSet()
        .length;
    return uniqueTransactionDays >= 3;
  }

  bool _usesAccessibleGoalLayout(BuildContext context) {
    const referenceFontSize = 16.0;
    final scaledFontSize =
        MediaQuery.textScalerOf(context).scale(referenceFontSize);
    return scaledFontSize / referenceFontSize >= 1.25;
  }

  Widget _buildGoalsHeader(BuildContext context, bool useAccessibleLayout) {
    final title = Text(
      'Goals',
      style: TextStyleManager.titleStyle(context),
    );
    final viewAllLabelStyle = TextStyleManager.captionStyle(context).copyWith(
      color: Theme.of(context).colorScheme.secondary,
      fontWeight: FontWeight.w600,
    );

    Widget buildViewAll() {
      return TextButton.icon(
        onPressed: () => Get.to(() => const GoalsScreen()),
        iconAlignment: IconAlignment.end,
        icon: const Icon(Icons.arrow_forward_ios_rounded, size: 12),
        label: Text('View All', style: viewAllLabelStyle),
      );
    }

    Widget buildForecastToggle(bool forecastEnabled) {
      final theme = Theme.of(context);
      final colorScheme = theme.colorScheme;
      Widget pill(bool value, String text) {
        final selected = forecastEnabled == value;
        return InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () async {
            if (forecastEnabled == value) return;
            await StorageManager().setDashboardForecastEnabled(value);
            FunnelTelemetryService.instance.track(
              FunnelEvent.forecastToggled,
              properties: {'source': 'dashboard', 'enabled': value},
            );
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: selected ? colorScheme.primary : Colors.transparent,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Text(
              text,
              style: TextStyleManager.captionStyle(context).copyWith(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: selected
                    ? colorScheme.onPrimary
                    : colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        );
      }

      return Container(
        key: const ValueKey('dashboard-forecast-toggle'),
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: colorScheme.outlineVariant),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            pill(false, 'Cash'),
            pill(true, 'Forecast'),
          ],
        ),
      );
    }

    return Obx(() {
      StorageManager.rhythmRevision.value;
      final showViewAll = GoalController.to.goals.isNotEmpty;
      final showForecastToggle = showViewAll &&
          GoalXFeatureFlags.isEnabled(GoalXFeatureFlag.forecastLayer);
      final forecastEnabled = StorageManager().isDashboardForecastEnabled();
      final theme = Theme.of(context);
      final stackHeader = useAccessibleLayout ||
          MediaQuery.sizeOf(context).width < 420;

      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (stackHeader) ...[
            Row(
              children: [
                Expanded(child: title),
                if (showViewAll) buildViewAll(),
              ],
            ),
            if (showForecastToggle) ...[
              const SizedBox(height: 4),
              buildForecastToggle(forecastEnabled),
            ],
          ] else
            Row(
              children: [
                Expanded(child: title),
                if (showForecastToggle) ...[
                  buildForecastToggle(forecastEnabled),
                  const SizedBox(width: 4),
                ],
                if (showViewAll) buildViewAll(),
              ],
            ),
          if (showForecastToggle && forecastEnabled) ...[
            const SizedBox(height: 6),
            Text(
              'Illustrative forecast — not guaranteed (solid bars remain recorded cash).',
              key: const ValueKey('dashboard-forecast-banner'),
              style: TextStyleManager.captionStyle(context).copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      );
    });
  }

  @override
  void dispose() {
    _transactionsWorker?.dispose();
    _authWorker?.dispose();
    _goalAddedWorker?.dispose();
    _goalsScrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: _refreshDashboard,
      child: FutureBuilder(
        future: _initialDataLoading,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return Center(
              child: CircularProgressIndicator(
                valueColor: AlwaysStoppedAnimation<Color>(
                  Theme.of(context).brightness == Brightness.dark
                      ? Colors.lightBlue[300]!
                      : Theme.of(context).colorScheme.primary,
                ),
              ),
            );
          }

          // If there was an error, show error state
          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.cloud_off_rounded, size: 40),
                    const SizedBox(height: 12),
                    const Text(
                      'Dashboard data could not be loaded.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: _retryInitialLoad,
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            );
          }

          // Data loaded, show the dashboard
          return LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final useAccessibleGoalLayout =
                  _usesAccessibleGoalLayout(context);
              final proportionalGoalRailHeight = constraints.maxHeight * 0.25;
              final compactGoalRailHeight = proportionalGoalRailHeight < 168
                  ? 168.0
                  : proportionalGoalRailHeight;
              return SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Search & filter header
                    SearchFilterHeader(
                      searchScope: SearchScope.all,
                      searchHint: 'Search goals, transactions, accounts…',
                      onActiveChanged: _setSearchActive,
                      useParentScrollForResults: true,
                      resultsSemanticsIdentifier: 'dashboard-search-results',
                      filtersInSheet: true,
                      availableFilters: const {
                        FilterType.dateRange,
                        FilterType.transactionType,
                        FilterType.goalStatus,
                      },
                    ),
                    if (!_isSearchActive) ...[
                      // Only show transaction chart section if we have enough data
                      Obx(() {
                        if (_hasSufficientTransactionData()) {
                          return Padding(
                            padding: context.responsiveHorizontalPadding,
                            child: Card(
                              key: const ValueKey(
                                'dashboard-activity-summary',
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(
                                  DesignTokens.spacingL,
                                ),
                                child: Column(
                                  children: [
                                    _buildFilterOptions(),
                                    const SizedBox(
                                      height: DesignTokens.spacingM,
                                    ),
                                    _buildTransactionChart(),
                                    const SizedBox(
                                      height: DesignTokens.spacingL,
                                    ),
                                    _buildMonthSelector(),
                                  ],
                                ),
                              ),
                            ),
                          );
                        } else {
                          // Don't show anything if not enough data
                          return const SizedBox.shrink();
                        }
                      }),
                      if (GoalXFeatureFlags.isEnabled(
                              GoalXFeatureFlag.proactiveInsights) &&
                          Get.isRegistered<AccountController>())
                        Obx(() {
                          // Depend on reactive goal/account/transaction/dismiss observables.
                          _insightRefreshVersion.value;
                          StorageManager.rhythmRevision.value;
                          final goals = GoalController.to.goals.toList();
                          final accounts =
                              AccountController.to.accounts.toList();
                          final transactions =
                              TransactionController.to.transactions.toList();
                          final storage = StorageManager();
                          final now = DateTime.now();
                          final todayKey =
                              '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
                          final symbol =
                              HomeController.to.selectedCurrency.value?.symbol ??
                                  '₹';
                          final insights = DashboardInsightService.evaluate(
                            goals: goals,
                            accounts: accounts,
                            transactions: transactions,
                            occurrences: const [],
                            now: now,
                            currencySymbol: symbol,
                            paydayDayOfMonth: storage.getPaydayDayOfMonth(),
                            lastPaydaySplitMonth:
                                storage.getLastPaydaySplitMonth(),
                            monthlyBaselineExpenses:
                                storage.getMonthlyBaselineExpenses(),
                            isDismissed: (id) =>
                                storage.isInsightDismissedForDate(id, todayKey),
                          );
                          return DashboardInsightStrip(
                            insights: insights,
                            onAction: (insight) => _handleInsightAction(insight),
                            onDismiss: (insight) async {
                              await storage.dismissInsightForDate(
                                  insight.id, todayKey);
                              FunnelTelemetryService.instance.track(
                                FunnelEvent.insightDismissed,
                                properties: {'insight_kind': insight.kind.name},
                              );
                              _insightRefreshVersion.value++;
                            },
                          );
                        }),
                      const SizedBox(height: DesignTokens.spacingXl),
                      // Goals header with View All
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          DesignTokens.spacingL,
                          0,
                          DesignTokens.spacingL,
                          DesignTokens.spacingS,
                        ),
                        child:
                            _buildGoalsHeader(context, useAccessibleGoalLayout),
                      ),
                      // Horizontal list for Goals - Updated to use dashboardGoals
                      Obx(() {
                        // Use dashboardGoals instead of goals to exclude completed goals
                        if (GoalController.to.dashboardGoals.isEmpty) {
                          final state = UserProfileController
                              .to.initialFinancePresentationState;
                          if (state != InitialFinanceSyncState.idle) {
                            return _buildInitialFinanceSyncState('goals');
                          }
                          return _buildEmptyGoalsSection(
                            hasSavedGoals: GoalController.to.goals.isNotEmpty,
                          );
                        }
                        if (useAccessibleGoalLayout) {
                          return Padding(
                            padding: const EdgeInsets.fromLTRB(
                              DesignTokens.spacingL,
                              0,
                              DesignTokens.spacingL,
                              DesignTokens.spacingS,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: GoalController.to.dashboardGoals
                                  .map((goal) => Padding(
                                        padding: const EdgeInsets.only(
                                          bottom: DesignTokens.spacingM,
                                        ),
                                        child: _buildGoalCard(
                                          context,
                                          goal,
                                          useAccessibleLayout: true,
                                        ),
                                      ))
                                  .toList(growable: false),
                            ),
                          );
                        }
                        final cachedNoticeLabels = <String>[];
                        for (final goal in GoalController.to.dashboardGoals) {
                          if (goal.isRecurring) continue;
                          final readiness =
                              GoalProgressReadiness.forGoal(goal.uuid);
                          if (!readiness.needsQualification ||
                              !readiness.hasSavedRecords) {
                            continue;
                          }
                          final savedAmount = TransactionController
                              .to.transactions
                              .where((tx) => tx.goalUuid == goal.uuid)
                              .fold(
                                  0.0,
                                  (sum, tx) =>
                                      sum +
                                      (tx.type == 'credit'
                                          ? tx.amount
                                          : -tx.amount));
                          cachedNoticeLabels.add(
                            '${HomeController.to.selectedCurrency.value?.symbol} '
                            '${savedAmount.toStringAsFixed(2)} saved on this device',
                          );
                        }
                        return LayoutBuilder(
                          builder: (context, railConstraints) {
                            const nextCardPeek = 52.0;
                            const cardGap = DesignTokens.spacingM;
                            final compactCardWidth = (railConstraints.maxWidth -
                                    DesignTokens.spacingL -
                                    cardGap -
                                    nextCardPeek)
                                .clamp(240.0, 340.0)
                                .toDouble();
                            var cachedNoticeHeight = 0.0;
                            for (final label in cachedNoticeLabels) {
                              final painter = TextPainter(
                                text: TextSpan(
                                  text: label,
                                  style: DefaultTextStyle.of(context)
                                      .style
                                      .merge(Theme.of(context)
                                          .textTheme
                                          .bodySmall),
                                ),
                                textDirection: Directionality.of(context),
                                textScaler: MediaQuery.textScalerOf(context),
                                locale: Localizations.maybeLocaleOf(context),
                              )..layout(maxWidth: compactCardWidth - 2 * 16);
                              // Card margins/padding are already in the base
                              // rail. The notice adds this one unspaced block.
                              if (painter.height > cachedNoticeHeight) {
                                cachedNoticeHeight = painter.height;
                              }
                              painter.dispose();
                            }
                            return Obx(() {
                              StorageManager.rhythmRevision.value;
                              final forecastPadding =
                                  GoalXFeatureFlags.isEnabled(
                                              GoalXFeatureFlag.forecastLayer) &&
                                          StorageManager()
                                              .isDashboardForecastEnabled()
                                      ? 34.0
                                      : 0.0;
                              return Semantics(
                                identifier: 'dashboard-goal-rail',
                                container: true,
                                explicitChildNodes: true,
                                child: SizedBox(
                                  key: const ValueKey('dashboard-goal-rail'),
                                  height: compactGoalRailHeight +
                                      cachedNoticeHeight +
                                      forecastPadding,
                                  child: ListView.separated(
                                    controller: _goalsScrollController,
                                    scrollDirection: Axis.horizontal,
                                    padding: const EdgeInsets.fromLTRB(
                                      DesignTokens.spacingL,
                                      0,
                                      DesignTokens.spacingXl,
                                      DesignTokens.spacingS,
                                    ),
                                    itemCount:
                                        GoalController.to.dashboardGoals.length,
                                    separatorBuilder: (_, __) => const SizedBox(
                                      width: cardGap,
                                    ),
                                    itemBuilder: (context, index) {
                                      final goal = GoalController
                                          .to.dashboardGoals[index];
                                      return _buildGoalCard(
                                        context,
                                        goal,
                                        compactWidth: compactCardWidth,
                                      );
                                    },
                                  ),
                                ),
                              );
                            });
                          },
                        );
                      }),
                      Obx(() {
                        final pulseGoals = GoalController.to.dashboardGoals
                            .where((goal) =>
                                !goal.isRecurring &&
                                goal.monthlyCommitment != null &&
                                !goal.pulsePaused)
                            .toList(growable: false);
                        if (pulseGoals.isEmpty) return const SizedBox.shrink();
                        return Padding(
                          padding: const EdgeInsets.fromLTRB(
                            DesignTokens.spacingL,
                            DesignTokens.spacingXl,
                            DesignTokens.spacingL,
                            0,
                          ),
                          child: Container(
                            key: const ValueKey('dashboard-pulse-summary'),
                            padding: const EdgeInsets.fromLTRB(
                              DesignTokens.spacingS,
                              DesignTokens.spacingL,
                              DesignTokens.spacingS,
                              DesignTokens.spacingS,
                            ),
                            decoration: BoxDecoration(
                              color: Theme.of(context)
                                  .colorScheme
                                  .secondaryContainer,
                              borderRadius: BorderRadius.circular(
                                DesignTokens.featureRadius,
                              ),
                              border: Border.all(
                                color: Theme.of(context)
                                    .colorScheme
                                    .secondary
                                    .withValues(alpha: 0.24),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: DesignTokens.spacingS,
                                  ),
                                  child: Text(
                                    'This month',
                                    style: TextStyleManager.titleStyle(context)
                                        .copyWith(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSecondaryContainer,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: DesignTokens.spacingM),
                                ...pulseGoals.map((goal) =>
                                    _buildGoalPulseDashboardCard(
                                        context, goal)),
                              ],
                            ),
                          ),
                        );
                      }),
                      // Header for Transactions
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
                        child: Text(
                          'Recent transactions',
                          style: TextStyleManager.titleStyle(context),
                        ),
                      ),
                      // Vertical list for Transactions
                      Obx(() {
                        if (TransactionController.to.transactions.isEmpty) {
                          final state = UserProfileController
                              .to.initialFinancePresentationState;
                          if (state != InitialFinanceSyncState.idle) {
                            return _buildInitialFinanceSyncState(
                                'transactions');
                          }
                          return _buildEmptyTransactionsSection();
                        }
                        final recentTransactions = TransactionController
                            .to.transactions
                            .toList(growable: false)
                          ..sort((a, b) => b.date.compareTo(a.date));
                        final visibleTransactions =
                            recentTransactions.take(5).toList(growable: false);
                        return ListView.builder(
                          physics: const NeverScrollableScrollPhysics(),
                          shrinkWrap: true,
                          itemCount: visibleTransactions.length,
                          itemBuilder: (context, index) {
                            final tx = visibleTransactions[index];
                            return _buildTransactionTile(context, tx);
                          },
                        );
                      }),
                    ],
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }

  Future<void> _handleInsightAction(DashboardInsight insight) async {
    FunnelTelemetryService.instance.track(
      FunnelEvent.insightActionTapped,
      properties: {'insight_kind': insight.kind.name},
    );
    switch (insight.kind) {
      case DashboardInsightKind.paydayReady:
        await Get.to(() => const PaydaySplitScreen());
        if (mounted) _insightRefreshVersion.value++;
        break;
      case DashboardInsightKind.overAllocatedCash:
        SaraHomeNavigation.instance.open(SaraHomeDestination.accounts);
        break;
      case DashboardInsightKind.emergencyRunway:
        SaraHomeNavigation.instance.open(SaraHomeDestination.plan);
        break;
      case DashboardInsightKind.upcomingObligation:
        final goal = GoalController.to.goals
            .firstWhereOrNull((g) => g.uuid == insight.goalUuid);
        if (goal != null) {
          await Get.to(() => GoalDetailsScreen(
                goal: goal,
                startRecordSavingOnOpen: true,
              ));
        } else {
          SaraHomeNavigation.instance.open(SaraHomeDestination.plan);
        }
        break;
      case DashboardInsightKind.accountMaturity:
        final account = AccountController.to.accounts
            .firstWhereOrNull((a) => a.uuid == insight.accountUuid);
        if (account != null) {
          await Get.to(() => AccountDetailsScreen(account: account));
        } else {
          SaraHomeNavigation.instance.open(SaraHomeDestination.accounts);
        }
        break;
    }
  }
}
