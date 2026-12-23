import 'package:flutter/material.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:flutter/semantics.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/user_profile_controller.dart';
import 'package:goal_x/models/search_filter.dart';
import 'package:goal_x/models/search_result.dart';
import 'package:goal_x/screens/goal_creation_screen.dart';
import 'package:goal_x/services/local_search_service.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/recurring_goal_service.dart';
import 'package:goal_x/utils/datetime_utils.dart';
import 'package:goal_x/widgets/empty_state_widget.dart';
import 'package:goal_x/widgets/goalx_avatar_art.dart';
import 'package:goal_x/widgets/goal_progress_readiness.dart';
import 'package:goal_x/widgets/search_filter_header.dart';
import 'package:goal_x/utils/responsive_utils.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';
import '../controllers/archived_controller.dart';
import '../controllers/goal_controller.dart';
import '../models/savings_goal.dart';
import '../database/DBHelper.dart';
import '../firebase/firebase_controller.dart';
import '../services/finance_owner_guard.dart';
import 'goal_details_screen.dart';

class GoalsScreen extends StatefulWidget {
  const GoalsScreen({super.key});

  @override
  State<GoalsScreen> createState() => _GoalsScreenState();
}

class _GoalsScreenState extends State<GoalsScreen> {
  /// 0 = Active, 1 = Archived
  final _tabIndex = 0.obs;
  final _searchQuery = ''.obs;
  final _searchFilter = const FilterConfig(goalStatus: 'active').obs;

  List<SavingsGoal> _matchingGoals(Iterable<SavingsGoal> goals) {
    final query = _searchQuery.value.toLowerCase();
    return _searchFilter.value.apply([
      for (final goal in goals)
        if (goal.deletedAt == null &&
            (goal.title ?? '').toLowerCase().contains(query))
          SearchResult(type: SearchResultType.goal, title: goal.title ?? '',
              subtitle: '', icon: Icons.track_changes_rounded, data: goal),
    ]).map((result) => result.data as SavingsGoal).toList();
  }

  /// Check if goal is on track to meet its target date.
  bool _isGoalOnTrack(SavingsGoal goal, double savedAmount) {
    final today = DateTime.now();
    if (goal.targetDate == null || goal.targetDate!.isBefore(today)) {
      return false;
    }
    final savingRate = savedAmount / 30;
    final remainingDays = goal.targetDate!.difference(today).inDays;
    final projectedSaving = savingRate * remainingDays;
    return (savedAmount + projectedSaving) >= goal.targetAmount;
  }

  double _savedAmount(SavingsGoal goal) {
    return GoalController.to.calculateGoalCurrentAmount(goal.id, goal.uuid);
  }

  Future<bool> _dismissActiveGoal(
    SavingsGoal goal,
    DismissDirection direction,
  ) async {
    final index = GoalController.to.goals
        .indexWhere((candidate) => candidate.uuid == goal.uuid);
    if (index < 0) return false;
    await GoalController.to.dismissGoal(index, direction, context);
    return !GoalController.to.goals
        .any((candidate) => candidate.uuid == goal.uuid);
  }

  Future<bool> _unarchiveArchivedGoal(SavingsGoal goal) async {
    await ArchivedController.to.unarchiveGoal(goal, context);
    return !ArchivedController.to.archivedGoals
        .any((candidate) => candidate.uuid == goal.uuid);
  }

  Future<bool> _deleteArchivedGoal(SavingsGoal goal) async {
    final undoOwner = FirebaseController.to.firebaseUser.value?.uid;
    final undoEpoch = FinanceOwnerGuard.instance.sessionEpoch;
    try {
      final result = await ArchivedController.to.deleteArchivedGoal(goal);
      if (!mounted) return result == ArchivedGoalDeleteResult.deleted;

      if (result == ArchivedGoalDeleteResult.keptArchivedForHistory) {
        CommonUtils.showCommonToast(
          'Goal kept archived',
          '"${goal.title}" has recorded activity.',
        );
        return false;
      }

      final deleted = await DBHelper.mInstance.getGoalByUuid(goal.uuid);
      CommonUtils.showCommonToast(
        'Goal deleted',
        '"${goal.title}"',
        actionLabel: 'Undo',
        onAction: () async {
          try {
            if (undoOwner == null || deleted == null) {
              throw StateError('Missing Undo owner or revision.');
            }
            await ArchivedController.to
                .undoDeletedGoal(goal, deleted, undoOwner, undoEpoch);
          } catch (_) {
            CommonUtils.showCommonToast(
              'Undo failed',
              'The goal was not restored.',
            );
          }
        },
      );
      return true;
    } catch (_) {
      try {
        await ArchivedController.to.fetchArchivedGoals();
      } catch (_) {
        // Keep the current cache if reloading also fails.
      }
      if (mounted) {
        CommonUtils.showCommonToast(
          'Goal not deleted',
          'Please try again.',
        );
      }
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Goals'),
        actions: [
          IconButton(
            icon: const Icon(Icons.add_rounded),
            tooltip: 'New Goal',
            onPressed: () => Get.to(() => GoalCreationScreen(key: UniqueKey())),
          ),
        ],
      ),
      body: NestedScrollView(
        headerSliverBuilder: (context, innerBoxIsScrolled) => [
          // Search & filter header
          SliverToBoxAdapter(
              child: SearchFilterHeader(
            searchScope: SearchScope.goalsOnly,
            searchHint: 'Search goals\u2026',
            showResults: false,
            filtersInSheet: true,
            initialFilter: const FilterConfig(goalStatus: 'active'),
            onQueryChanged: (query) => _searchQuery.value = query.trim(),
            onFilterChanged: (filter) {
              _searchFilter.value = filter;
              _tabIndex.value = filter.goalStatus == 'archived' ? 1 : 0;
            },
            availableFilters: const {
              FilterType.dateRange,
              FilterType.goalStatus,
            },
          )),

        ],
        // Coordinate the header with the list when the keyboard or enlarged
        // text leaves too little room for fixed search results and tabs.
        body: Obx(() {
          if (_tabIndex.value == 0) {
            return _buildActiveGoalsList(colorScheme);
          } else {
            return _buildArchivedGoalsList(colorScheme);
          }
        }),
      ),
    );
  }

  // ── Active goals list ────────────────────────────────────────────
  Widget _buildActiveGoalsList(ColorScheme colorScheme) {
    return Obx(() {
      final goals = _matchingGoals(GoalController.to.goals);
      if (goals.isEmpty) {
        return _searchQuery.value.isNotEmpty ||
          _searchFilter.value.dateRange != null ||
          _searchFilter.value.goalStatus == 'completed'
          ? _buildNoMatches() : _buildEmptyState();
      }

      return RefreshIndicator(
        onRefresh: () async => await GoalController.to.fetchGoals(),
        child: _buildResponsiveGoalList(
          goals,
          (goal) => Dismissible(
            key: Key('active-goal-${goal.id}'),
            background: _buildGoalSwipeBackground(Icons.archive_rounded),
            secondaryBackground: _buildGoalSwipeBackground(
              Icons.delete_rounded,
              destructive: true,
            ),
            confirmDismiss: (direction) => _dismissActiveGoal(goal, direction),
            child: Semantics(
              container: true,
              customSemanticsActions: {
                const CustomSemanticsAction(label: 'Archive goal'): () =>
                    _dismissActiveGoal(goal, DismissDirection.startToEnd),
                const CustomSemanticsAction(label: 'Delete goal'): () =>
                    _dismissActiveGoal(goal, DismissDirection.endToStart),
              },
              child: _buildCompactGoalCard(goal),
            ),
          ),
        ),
      );
    });
  }

  // ── Archived goals list ──────────────────────────────────────────
  Widget _buildArchivedGoalsList(ColorScheme colorScheme) {
    return Obx(() {
      final archivedGoals = _matchingGoals(ArchivedController.to.archivedGoals);
      if (archivedGoals.isEmpty) {
        return _searchQuery.value.isNotEmpty ||
          _searchFilter.value.dateRange != null
          ? _buildNoMatches() : _buildArchivedEmptyState();
      }

      return RefreshIndicator(
        onRefresh: ArchivedController.to.fetchArchivedGoals,
        child: _buildResponsiveGoalList(
          archivedGoals,
          (goal) => Dismissible(
            key: Key('archived-goal-${goal.id}'),
            background: _buildGoalSwipeBackground(Icons.unarchive_rounded),
            secondaryBackground: _buildGoalSwipeBackground(
              Icons.delete_rounded,
              destructive: true,
            ),
            confirmDismiss: (direction) =>
                direction == DismissDirection.startToEnd
                    ? _unarchiveArchivedGoal(goal)
                    : _deleteArchivedGoal(goal),
            child: Semantics(
              container: true,
              customSemanticsActions: {
                const CustomSemanticsAction(label: 'Unarchive goal'): () =>
                    _unarchiveArchivedGoal(goal),
                const CustomSemanticsAction(label: 'Delete goal'): () =>
                    _deleteArchivedGoal(goal),
              },
              child: _buildCompactGoalCard(goal),
            ),
          ),
        ),
      );
    });
  }

  Widget _buildGoalSwipeBackground(IconData icon, {bool destructive = false}) {
    final states = InteractionStateColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Container(
      // Match the card footprint; the inter-card gap stays canvas during a swipe.
      margin: const EdgeInsets.only(bottom: DesignTokens.spacingS),
      alignment: destructive
          ? AlignmentDirectional.centerEnd
          : AlignmentDirectional.centerStart,
      padding: const EdgeInsets.symmetric(horizontal: DesignTokens.spacingM),
      decoration: BoxDecoration(
        color:
            destructive ? scheme.errorContainer : states.informationBackground,
        borderRadius: DesignTokens.cardBorderRadius,
      ),
      child: Icon(
        icon,
        color: destructive
            ? scheme.onErrorContainer
            : states.informationForeground,
      ),
    );
  }

  Widget _buildResponsiveGoalList(
    List<SavingsGoal> goals,
    Widget Function(SavingsGoal goal) itemBuilder,
  ) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final twoColumns =
            ResponsiveUtils.isDesktop(context) && constraints.maxWidth >= 760;
        final rowCount = twoColumns ? (goals.length + 1) ~/ 2 : goals.length;

        return ListView.builder(
          padding: const EdgeInsets.only(
            left: DesignTokens.spacingL,
            right: DesignTokens.spacingL,
            bottom: 80,
          ),
          itemCount: rowCount,
          itemBuilder: (context, rowIndex) {
            if (!twoColumns) return itemBuilder(goals[rowIndex]);

            final firstIndex = rowIndex * 2;
            final secondIndex = firstIndex + 1;
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: itemBuilder(goals[firstIndex])),
                const SizedBox(width: DesignTokens.spacingM),
                Expanded(
                  child: secondIndex < goals.length
                      ? itemBuilder(goals[secondIndex])
                      : const SizedBox.shrink(),
                ),
              ],
            );
          },
        );
      },
    );
  }

  // ── Compact goal card (~76px) ────────────────────────────────────
  Widget _buildCompactGoalCard(SavingsGoal goal) {
    if (goal.isRecurring) return _buildRecurringCompactGoalCard(goal);
    // ListView builds cards after the parent Obx finishes tracking reads.
    // Own the ledger dependency here so hydration and edits update the card.
    return Obx(() {
      final readiness = GoalProgressReadiness.forGoal(goal.uuid);
      return _buildOneTimeCompactGoalCard(goal, readiness);
    });
  }

  Widget _buildOneTimeCompactGoalCard(
      SavingsGoal goal, GoalProgressReadiness readiness) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final saved = _savedAmount(goal);
    final target = goal.targetAmount;
    final progress = target > 0 ? (saved / target).clamp(0.0, 1.0) : 0.0;
    final percentage = (progress * 100).toStringAsFixed(0);
    final onTrack = _isGoalOnTrack(goal, saved);
    final onTrackColor = theme.brightness == Brightness.dark
        ? const Color(0xFF81C784)
        : const Color(0xFF2E7D32);

    return Card(
      margin: const EdgeInsets.only(bottom: DesignTokens.spacingS),
      child: InkWell(
        borderRadius: BorderRadius.circular(DesignTokens.cardRadius),
        onTap: () => Get.to(() => GoalDetailsScreen(goal: goal)),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: DesignTokens.spacingM,
            vertical: DesignTokens.spacingM,
          ),
          child: Row(
            children: [
              if (readiness.needsQualification)
                SizedBox(
                  width: 44,
                  height: 44,
                  child: Icon(
                    readiness.isPending
                        ? Icons.sync_rounded
                        : Icons.cloud_off_rounded,
                    color: colorScheme.onSurfaceVariant,
                  ),
                )
              else
                // ── Circular progress indicator ──
                SizedBox(
                  width: 44,
                  height: 44,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      CircularProgressIndicator(
                        value: progress,
                        strokeWidth: 3.5,
                        backgroundColor: colorScheme.outline.withOpacity(0.15),
                        valueColor: AlwaysStoppedAnimation<Color>(
                          goal.completed
                              ? Colors.green
                              : (progress >= 1.0
                                  ? Colors.green
                                  : colorScheme.primary),
                        ),
                      ),
                      SizedBox(
                        width: 28,
                        height: 28,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            '$percentage%',
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: colorScheme.onSurface,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(width: DesignTokens.spacingM),

              // ── Title + subtitle ──
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Title row with badges
                    Row(
                      children: [
                        if (goal.completed)
                          Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: Icon(Icons.check_circle_rounded,
                                color: Colors.green, size: 14),
                          ),
                        Expanded(
                          child: Text(
                            goal.title ?? 'Unnamed Goal',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                              decoration: goal.completed
                                  ? TextDecoration.lineThrough
                                  : TextDecoration.none,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (goal.archived)
                          _buildBadge(
                            'Archived',
                            colorScheme.outline,
                            colorScheme,
                            textColor: colorScheme.onSurfaceVariant,
                          ),
                        if (goal.completed && !goal.archived)
                          _buildBadge('Done', Colors.green, colorScheme),
                      ],
                    ),
                    const SizedBox(height: 3),

                    // Keep the financial amounts visible when due text is long.
                    Obx(() {
                      final sym =
                          HomeController.to.selectedCurrency.value?.symbol ??
                              '\u20B9';
                      final dueText = !goal.completed && goal.targetDate != null
                          ? DateTimeUtils.getRemainingDaysMessage(
                              goal.targetDate!)
                          : null;
                      final subtitleStyle = theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        fontSize: 12,
                      );
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (dueText != null)
                            Text(
                              dueText,
                              style: subtitleStyle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          if (readiness.needsQualification)
                            GoalProgressSyncNotice(
                              readiness: readiness,
                              savedAmount: '$sym${saved.toStringAsFixed(0)}',
                              targetAmount:
                                  'Target: $sym${target.toStringAsFixed(0)}',
                            )
                          else
                            Text(
                              '$sym${saved.toStringAsFixed(0)} / $sym${target.toStringAsFixed(0)}',
                              style: subtitleStyle?.copyWith(
                                color: colorScheme.onSurface,
                              ),
                            ),
                        ],
                      );
                    }),
                  ],
                ),
              ),

              const SizedBox(width: DesignTokens.spacingS),

              // ── On-track indicator ──
              if (!readiness.needsQualification &&
                  !goal.completed &&
                  !goal.archived)
                Semantics(
                  label: onTrack ? 'Goal is on track' : 'Goal needs attention',
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                    decoration: BoxDecoration(
                      color: (onTrack ? onTrackColor : colorScheme.error)
                          .withValues(alpha: 0.10),
                      borderRadius:
                          BorderRadius.circular(DesignTokens.radiusFull),
                    ),
                    child: Text(
                      onTrack ? 'On track' : 'Review',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: onTrack ? onTrackColor : colorScheme.onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              if (goal.completed)
                Icon(Icons.chevron_right_rounded,
                    size: 18, color: colorScheme.onSurface.withOpacity(0.3)),
              if (goal.archived)
                Icon(Icons.chevron_right_rounded,
                    size: 18, color: colorScheme.onSurface.withOpacity(0.3)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRecurringCompactGoalCard(SavingsGoal goal) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    if (goal.archived) {
      return Card(
        margin: const EdgeInsets.only(bottom: DesignTokens.spacingS),
        child: ListTile(
          onTap: () => Get.to(() => GoalDetailsScreen(goal: goal)),
          leading: const Icon(Icons.event_repeat_rounded),
          title: Text(
            goal.title ?? 'Unnamed Goal',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            '${GoalScheduleService.frequencyLabel(goal.resolvedRecurrenceFrequency, interval: goal.recurrenceInterval)} · archived',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: const Icon(Icons.chevron_right_rounded),
        ),
      );
    }

    return FutureBuilder<RecurringGoalSnapshot?>(
      future: RecurringGoalService.to.snapshot(goal),
      builder: (context, state) {
        final snapshot = state.data;
        final progress = snapshot == null || snapshot.targetAmount <= 0
            ? 0.0
            : (snapshot.recordedAmount / snapshot.targetAmount).clamp(0.0, 1.0);
        final isOverdue = snapshot?.status.name == 'overdue';
        final isReady =
            snapshot != null && (snapshot.funded || snapshot.fulfilled);
        final statusColor = isOverdue
            ? colorScheme.error
            : isReady
                ? const Color(0xFF2E7D32)
                : colorScheme.primary;
        final statusLabel = state.connectionState == ConnectionState.waiting
            ? 'Loading'
            : snapshot == null
                ? 'Review'
                : isOverdue
                    ? 'Overdue'
                    : snapshot.fulfilled
                        ? 'Paid'
                        : snapshot.funded
                            ? 'Ready'
                            : snapshot.recordedAmount > 0
                                ? 'In progress'
                                : 'Upcoming';
        final currencySymbol =
            HomeController.to.selectedCurrency.value?.symbol ?? '₹';

        return Card(
          key: ValueKey('recurring-goal-${goal.uuid}'),
          margin: const EdgeInsets.only(bottom: DesignTokens.spacingS),
          child: InkWell(
            borderRadius: BorderRadius.circular(DesignTokens.cardRadius),
            onTap: () => Get.to(() => GoalDetailsScreen(goal: goal)),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: DesignTokens.spacingM,
                vertical: DesignTokens.spacingM,
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 44,
                    height: 44,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        CircularProgressIndicator(
                          value: progress,
                          strokeWidth: 3.5,
                          backgroundColor:
                              colorScheme.outline.withValues(alpha: 0.15),
                          valueColor:
                              AlwaysStoppedAnimation<Color>(statusColor),
                        ),
                        Icon(
                          goal.isRecurringObligation
                              ? Icons.receipt_long_outlined
                              : Icons.savings_outlined,
                          size: 18,
                          color: statusColor,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: DesignTokens.spacingM),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          goal.title ?? 'Unnamed Goal',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 3),
                        Text(
                          snapshot == null
                              ? GoalScheduleService.frequencyLabel(
                                  goal.resolvedRecurrenceFrequency,
                                  interval: goal.recurrenceInterval,
                                )
                              : DateTimeUtils.getRemainingDaysMessage(
                                  snapshot.window.dueDate,
                                ),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                            fontSize: 12,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (snapshot != null)
                          Text(
                            '$currencySymbol${snapshot.recordedAmount.toStringAsFixed(0)} / '
                            '$currencySymbol${snapshot.targetAmount.toStringAsFixed(0)}',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurface,
                              fontSize: 12,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: DesignTokens.spacingS),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                    decoration: BoxDecoration(
                      color: statusColor.withValues(alpha: 0.1),
                      borderRadius:
                          BorderRadius.circular(DesignTokens.radiusFull),
                    ),
                    child: Text(
                      statusLabel,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: statusColor,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildBadge(String label, Color borderColor, ColorScheme colorScheme,
      {Color? textColor}) {
    return Container(
      margin: const EdgeInsets.only(left: 6),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: borderColor.withOpacity(0.5)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w500,
          color: textColor ?? borderColor,
        ),
      ),
    );
  }

  // ── Empty states ─────────────────────────────────────────────────
  Widget _buildNoMatches() => const Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        GoalXAvatarArt(mood: GoalXAvatarMood.searching, size: Size(84, 64)),
        SizedBox(height: 8),
        Text('No matching goals'),
      ],
    ),
  );

  Widget _buildEmptyState() {
    return EmptyStateWidget(
      title: 'No Saving Goals Yet',
      showFriendlyExpression: ArchivedController.to.archivedGoals.isEmpty,
      artwork: EmptyStateArtwork.goals,
      animateArtwork: GoalController.to.goals.isEmpty &&
          Get.isRegistered<UserProfileController>() &&
          UserProfileController.to.initialFinancePresentationState ==
              InitialFinanceSyncState.idle,
      message: 'Start creating goals to track your financial progress',
      icon: Icons.track_changes_outlined,
      actionLabel: 'Create Goal',
      onActionPressed: () => Get.to(() => GoalCreationScreen(key: UniqueKey())),
      showQuote: true,
    );
  }

  Widget _buildArchivedEmptyState() {
    return EmptyStateWidget(
      title: 'No Archived Goals',
      artwork: EmptyStateArtwork.archive,
      message: 'You have not archived any goals yet.',
      icon: Icons.archive_outlined,
      showQuote: true,
    );
  }
}
