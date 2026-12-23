import 'dart:async';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:goal_x/models/search_filter.dart';
import 'package:goal_x/models/search_result.dart';
import 'package:goal_x/screens/account_details_screen.dart';
import 'package:goal_x/screens/goal_details_screen.dart';
import 'package:goal_x/services/local_search_service.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/text_style_manager.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/archived_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'filter_chip_bar.dart';
import 'goalx_avatar_art.dart';

/// A reusable search bar + filter chip header that can be dropped into any
/// screen. Parameterized by [searchScope] and [availableFilters] so
/// the same widget works on Dashboard, Accounts, and Goals screens.
class SearchFilterHeader extends StatefulWidget {
  /// Which data sources to include in search.
  final SearchScope searchScope;

  /// Placeholder text for the search field.
  final String searchHint;

  /// Which filter chip groups to show (empty = no filter bar).
  final Set<FilterType> availableFilters;

  /// Optional custom tap handler. If null, default navigation is used.
  final void Function(SearchResult result)? onResultTap;

  /// Whether to auto-focus the search field.
  final bool autofocus;

  /// Page size. Additional matching results remain reachable with Show more.
  final int maxResults;
  final bool allowEmptyQuery;
  final String? goalUuid;
  final ValueChanged<FilterConfig>? onFilterChanged;
  final bool initiallyShowFilters;
  final bool filtersInSheet;
  final bool includeCompletedStatus;
  final FilterConfig initialFilter;
  final bool transactionFiltersFirst;
  final Map<String, String>? transactionLabels;

  /// Reports whether a query or filter is actively replacing parent content.
  final ValueChanged<bool>? onActiveChanged;

  /// Lets an existing entity list own query matching and result presentation.
  final ValueChanged<String>? onQueryChanged;
  final bool showResults;

  /// Lets an enclosing scroll view own result scrolling instead of using the
  /// shared bounded results viewport.
  final bool useParentScrollForResults;

  /// Stable accessibility identifier for the complete results region.
  final String resultsSemanticsIdentifier;

  const SearchFilterHeader({
    super.key,
    required this.searchScope,
    this.searchHint = 'Search…',
    this.availableFilters = const {},
    this.onResultTap,
    this.autofocus = false,
    this.maxResults = 50,
    this.allowEmptyQuery = false,
    this.goalUuid,
    this.onFilterChanged,
    this.initiallyShowFilters = false,
    this.filtersInSheet = false,
    this.includeCompletedStatus = true,
    this.initialFilter = FilterConfig.empty,
    this.transactionFiltersFirst = false,
    this.transactionLabels,
    this.onActiveChanged,
    this.onQueryChanged,
    this.showResults = true,
    this.useParentScrollForResults = false,
    this.resultsSemanticsIdentifier = 'search-results',
  }) : assert(maxResults > 0);

  @override
  State<SearchFilterHeader> createState() => _SearchFilterHeaderState();
}

class _SearchFilterHeaderState extends State<SearchFilterHeader> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  final _query = ''.obs;
  final _results = <SearchResult>[].obs;
  final _filter = Rx<FilterConfig>(FilterConfig.empty);
  final _showFilters = false.obs;
  final _visibleLimit = 50.obs;

  Timer? _debounce;
  late final Worker _filterWorker;
  Worker? _accountWorker;
  Worker? _archivedAccountWorker;
  Worker? _goalWorker;
  Worker? _archivedGoalWorker;
  Worker? _transactionWorker;
  bool _lastReportedActive = false;

  @override
  void initState() {
    super.initState();
    _visibleLimit.value = widget.maxResults;
    _showFilters.value = widget.initiallyShowFilters;
    _filter.value = widget.initialFilter;
    _controller.addListener(_onQueryChanged);

    // React to filter changes — re-apply on existing results
    _filterWorker = ever(_filter, (_) {
      _visibleLimit.value = widget.maxResults;
      widget.onFilterChanged?.call(_filter.value);
      _performSearch();
      _reportActiveState();
    });
    if (widget.allowEmptyQuery) _performSearch();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _filterWorker.dispose();
    _accountWorker?.dispose();
    _archivedAccountWorker?.dispose();
    _goalWorker?.dispose();
    _archivedGoalWorker?.dispose();
    _transactionWorker?.dispose();
    _controller.removeListener(_onQueryChanged);
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onQueryChanged() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () {
      _query.value = _controller.text;
      _visibleLimit.value = widget.maxResults;
      widget.onQueryChanged?.call(_query.value);
      _performSearch();
      _reportActiveState();
    });
  }

  void _reportActiveState() {
    final active = _query.value.trim().isNotEmpty || !_filter.value.isEmpty;
    if (active == _lastReportedActive) return;
    _lastReportedActive = active;
    widget.onActiveChanged?.call(active);
  }

  void _performSearch() {
    if (!widget.showResults) return;
    // Resolve controllers only once a query needs their data. Separate sync
    // stages can update each list while the user keeps the same query open.
    final hasQuery =
        _query.value.trim().isNotEmpty || widget.allowEmptyQuery ||
        !_filter.value.isEmpty;
    final usesGoals = widget.searchScope == SearchScope.all ||
        widget.searchScope == SearchScope.goalsOnly;
    final usesTransactions = widget.searchScope == SearchScope.all ||
        widget.searchScope == SearchScope.transactionsOnly;
    if (hasQuery && (usesGoals || usesTransactions)) {
      // Transaction matching also reads goal titles; goal subtitles read savings.
      _goalWorker ??= ever(GoalController.to.goals, (_) => _performSearch());
      _transactionWorker ??=
          ever(TransactionController.to.transactions, (_) => _performSearch());
    }
    if (hasQuery && (usesGoals || usesTransactions) &&
        Get.isRegistered<ArchivedController>()) {
      _archivedGoalWorker ??=
          ever(ArchivedController.to.archivedGoals, (_) => _performSearch());
    }
    if (_accountWorker == null &&
        hasQuery &&
        (widget.searchScope == SearchScope.all ||
            widget.searchScope == SearchScope.accountsOnly ||
            usesTransactions)) {
      _accountWorker =
          ever(AccountController.to.accounts, (_) => _performSearch());
      _archivedAccountWorker =
          ever(AccountController.to.archivedAccounts, (_) => _performSearch());
    }
    final raw = LocalSearchService.search(_query.value, widget.searchScope,
        allowEmptyQuery: widget.allowEmptyQuery || !_filter.value.isEmpty,
        goalUuid: widget.goalUuid);
    final filtered = LocalSearchService.applyFilters(raw, _filter.value);
    _results.value = filtered;
  }

  void _clearSearch() {
    _controller.clear();
    _query.value = '';
    _visibleLimit.value = widget.maxResults;
    _performSearch();
    widget.onQueryChanged?.call('');
    _reportActiveState();
  }

  void _onResultTapped(SearchResult result) {
    // Dismiss keyboard
    _focusNode.unfocus();

    if (widget.onResultTap != null) {
      widget.onResultTap!(result);
      return;
    }

    // Default navigation
    switch (result.type) {
      case SearchResultType.goal:
        Get.to(() => GoalDetailsScreen(goal: result.data as SavingsGoal));
        break;
      case SearchResultType.account:
        Get.to(() => AccountDetailsScreen(account: result.data as Account));
        break;
      case SearchResultType.transaction:
        // Navigate to the parent goal if available
        final tx = result.data as AccountTransaction;
        final parentGoal = [
          ...GoalController.to.goals,
          if (Get.isRegistered<ArchivedController>())
            ...ArchivedController.to.archivedGoals,
        ].firstWhereOrNull(
            (g) => g.uuid == tx.goalUuid && g.deletedAt == null);
        if (parentGoal != null) {
          Get.to(() => GoalDetailsScreen(goal: parentGoal));
        }
        break;
    }
  }

  Future<DateTimeRange?> _pickCustomDateRange() async {
    var firstDate = DateTime(2020);
    var lastDate = DateTime(2030);
    if (widget.goalUuid != null) {
      final today = DateUtils.dateOnly(DateTime.now());
      firstDate = DateTime(1900);
      lastDate = DateTime(today.year + 100, 12, 31);
      for (final tx in TransactionController.to.transactions) {
        if (tx.goalUuid != widget.goalUuid || tx.deletedAt != null) continue;
        final date = DateUtils.dateOnly(tx.date.toLocal());
        if (date.isBefore(firstDate)) firstDate = date;
        if (date.isAfter(lastDate)) lastDate = date;
      }
      // A selected preset may extend beyond today's recorded activity.
      final selection = _filter.value.dateRange;
      if (selection != null) {
        if (selection.start.isBefore(firstDate)) firstDate = selection.start;
        if (selection.end.isAfter(lastDate)) lastDate = selection.end;
      }
    }
    return showDateRangePicker(
      context: context,
      firstDate: firstDate,
      lastDate: lastDate,
      initialDateRange: _filter.value.dateRange,
    );
  }

  Future<void> _openFilterSheet() async {
    _focusNode.unfocus();
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: Obx(() => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(children: [
              Expanded(child: Text('Search filters',
                  style: Theme.of(sheetContext).textTheme.titleLarge)),
              TextButton(onPressed: () => _filter.value = widget.initialFilter,
                  child: const Text('Reset')),
              IconButton(tooltip: 'Close filters',
                  onPressed: () => Navigator.of(sheetContext).pop(),
                  icon: const Icon(Icons.close_rounded)),
            ]),
            for (final type in widget.availableFilters) ...[
              const SizedBox(height: 16),
              Text(switch (type) {
                FilterType.dateRange => 'Date range',
                FilterType.transactionType => 'Transaction type',
                FilterType.goalStatus => widget.searchScope == SearchScope.all
                    ? 'Goals and accounts' : 'Status',
              }, style: Theme.of(sheetContext).textTheme.titleSmall),
              if (type == FilterType.dateRange && widget.searchScope == SearchScope.all)
                const Text('Applies to goal due dates and transaction dates.'),
              const SizedBox(height: 8),
              FilterChipBar(
                availableFilters: {type},
                currentFilter: _filter.value,
                onFilterChanged: (filter) => _filter.value = filter,
                onPickCustomDateRange: _pickCustomDateRange,
                transactionLabels: widget.transactionLabels,
                wrapChips: true,
                includeCompletedStatus: widget.includeCompletedStatus,
                showClearAll: false,
              ),
            ],
          ],
        )),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasFilters = widget.availableFilters.isNotEmpty;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // ── Search bar row ──
        Padding(
          padding: const EdgeInsets.fromLTRB(
            DesignTokens.spacingL,
            DesignTokens.spacingS,
            DesignTokens.spacingL,
            DesignTokens.spacingXs,
          ),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _controller,
                  focusNode: _focusNode,
                  autofocus: widget.autofocus,
                  textInputAction: TextInputAction.search,
                  style: theme.textTheme.bodyMedium,
                  decoration: InputDecoration(
                    hintText: widget.searchHint,
                    hintStyle: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    prefixIcon: Icon(
                      Icons.search_rounded,
                      size: 20,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    suffixIcon: Obx(() => _query.value.isNotEmpty
                        ? Semantics(
                            identifier: 'search-clear',
                            button: true,
                            label: 'Clear search',
                            onTap: _clearSearch,
                            child: ExcludeSemantics(
                              child: IconButton(
                                icon: Icon(
                                  Icons.close_rounded,
                                  size: 18,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                                onPressed: _clearSearch,
                                tooltip: 'Clear search',
                              ),
                            ),
                          )
                        : const SizedBox.shrink()),
                    filled: true,
                    fillColor: theme.colorScheme.surfaceContainerHighest
                        .withOpacity(0.5),
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    border: OutlineInputBorder(
                      borderRadius:
                          BorderRadius.circular(DesignTokens.inputRadius),
                      borderSide: BorderSide.none,
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius:
                          BorderRadius.circular(DesignTokens.inputRadius),
                      borderSide: BorderSide.none,
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius:
                          BorderRadius.circular(DesignTokens.inputRadius),
                      borderSide: BorderSide(
                        color: theme.colorScheme.primary.withOpacity(0.5),
                        width: 1,
                      ),
                    ),
                    isDense: true,
                  ),
                ),
              ),
              if (hasFilters) ...[
                const SizedBox(width: DesignTokens.spacingS),
                Obx(() {
                  final activeCount = _filter.value.activeCount;
                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      IconButton(
                        icon: Icon(
                          _showFilters.value
                              ? Icons.filter_list_rounded
                              : Icons.filter_list_outlined,
                          color: activeCount > 0
                              ? theme.colorScheme.primary
                              : theme.colorScheme.onSurfaceVariant,
                        ),
                        onPressed: widget.filtersInSheet ? _openFilterSheet : () =>
                            _showFilters.value = !_showFilters.value,
                        tooltip: 'Filters',
                        visualDensity: VisualDensity.compact,
                        style: IconButton.styleFrom(
                          backgroundColor: activeCount > 0
                              ? theme.colorScheme.primary.withOpacity(0.08)
                              : null,
                          shape: RoundedRectangleBorder(
                            borderRadius:
                                BorderRadius.circular(DesignTokens.inputRadius),
                          ),
                        ),
                      ),
                      if (activeCount > 0)
                        Positioned(
                          top: 4,
                          right: 4,
                          child: Container(
                            width: 16,
                            height: 16,
                            decoration: BoxDecoration(
                              color: theme.colorScheme.primary,
                              shape: BoxShape.circle,
                            ),
                            child: Center(
                              child: Text(
                                '$activeCount',
                                style: TextStyle(
                                  color: theme.colorScheme.onPrimary,
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                }),
              ],
            ],
          ),
        ),

        // ── Filter chip bar (collapsible) ──
        if (hasFilters && !widget.filtersInSheet)
          Obx(() => AnimatedSize(
                duration: DesignTokens.durationMedium,
                curve: DesignTokens.curveStandard,
                alignment: Alignment.topCenter,
                child: _showFilters.value
                    ? FilterChipBar(
                        availableFilters: widget.availableFilters,
                        transactionFiltersFirst: widget.transactionFiltersFirst,
                        transactionLabels: widget.transactionLabels,
                        currentFilter: _filter.value,
                        onFilterChanged: (f) => _filter.value = f,
                        onPickCustomDateRange: _pickCustomDateRange,
                      )
                    : const SizedBox.shrink(),
              )),

        // ── Search results ──
        if (widget.showResults)
          Obx(() {
            if (!widget.allowEmptyQuery &&
                _query.value.isEmpty && _filter.value.isEmpty) {
              return const SizedBox.shrink();
            }
            if (_results.isEmpty) {
              return _buildNoResults(theme);
            }
            return _buildResults(theme);
          }),
      ],
    );
  }

  Widget _buildNoResults(ThemeData theme) {
    // Only show "no results" if user has typed something
    if (_query.value.isEmpty && !widget.allowEmptyQuery && _filter.value.isEmpty) {
      return const SizedBox.shrink();
    }

    return Semantics(
      container: true,
      identifier: 'search-no-results',
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: DesignTokens.spacingL,
          vertical: DesignTokens.spacingXl,
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const GoalXAvatarArt(
                mood: GoalXAvatarMood.searching,
                size: Size(84, 64),
              ),
              const SizedBox(height: DesignTokens.spacingS),
              Text(
                _query.value.isEmpty
                    ? 'No matching records.'
                    : 'No results for "${_query.value}"',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildResults(ThemeData theme) {
    // Group results by type
    final grouped = <SearchResultType, List<SearchResult>>{};
    for (final r in _results.take(_visibleLimit.value)) {
      grouped.putIfAbsent(r.type, () => []).add(r);
    }

    // Build section list
    final sections = <Widget>[];
    for (final type in SearchResultType.values) {
      final items = grouped[type];
      if (items == null || items.isEmpty) continue;

      // Section header
      final sectionLabel = items.first.sectionLabel;
      final resultCountLabel = items.length == 1 ? 'result' : 'results';
      sections.add(
        Semantics(
          container: true,
          header: true,
          identifier: 'search-section-${type.name}',
          label: '$sectionLabel, ${items.length} $resultCountLabel',
          child: ExcludeSemantics(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                DesignTokens.spacingL,
                DesignTokens.spacingM,
                DesignTokens.spacingL,
                DesignTokens.spacingXs,
              ),
              child: Row(
                children: [
                  Text(
                    sectionLabel,
                    style: TextStyleManager.captionStyle(context).copyWith(
                      fontWeight: FontWeight.w600,
                      color: theme.colorScheme.onSurfaceVariant,
                      letterSpacing: 0.5,
                    ),
                  ),
                  const SizedBox(width: DesignTokens.spacingXs),
                  Text(
                    '(${items.length})',
                    style: TextStyleManager.captionStyle(context).copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      // Result items
      for (var index = 0; index < items.length; index++) {
        sections.add(_buildResultTile(items[index], theme, index));
      }
    }

    if (_visibleLimit.value < _results.length) {
      sections.add(TextButton(
        key: const ValueKey('search-show-more'),
        onPressed: () => _visibleLimit.value += widget.maxResults,
        child: Text('Show more (${_results.length - _visibleLimit.value} remaining)'),
      ));
    }

    final results = Material(
      color: Colors.transparent,
      // The Dashboard owns scrolling. An inner viewport can leave visible
      // section headers out of iOS accessibility when the keyboard is open.
      child: widget.useParentScrollForResults
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: sections,
            )
          : ListView(
              primary: false,
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              children: sections,
            ),
    );
    final accessibleResults = Semantics(
      container: true,
      identifier: widget.resultsSemanticsIdentifier,
      child: results,
    );

    if (widget.useParentScrollForResults) return accessibleResults;

    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 320),
      child: accessibleResults,
    );
  }

  Widget _buildResultTile(
    SearchResult result,
    ThemeData theme,
    int typeIndex,
  ) {
    final isCredit = result.type == SearchResultType.transaction &&
        (result.data as AccountTransaction).type == 'credit';
    final iconColor = result.type == SearchResultType.transaction
        ? (isCredit ? Colors.green : Colors.red)
        : theme.colorScheme.primary;

    return Semantics(
      container: true,
      identifier: 'search-result-${result.type.name}-$typeIndex',
      button: true,
      child: InkWell(
        onTap: () => _onResultTapped(result),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: DesignTokens.spacingL,
            vertical: DesignTokens.spacingS,
          ),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: iconColor.withOpacity(0.1),
                  shape: BoxShape.circle,
                ),
                child: Icon(result.icon, size: 18, color: iconColor),
              ),
              const SizedBox(width: DesignTokens.spacingM),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      result.title,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                        color: theme.colorScheme.onSurface,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      result.subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: theme.colorScheme.onSurface.withOpacity(0.3),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
