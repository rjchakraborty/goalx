import 'package:flutter/material.dart';
import 'package:goal_x/models/search_filter.dart';
import 'package:goal_x/theme/design_tokens.dart';

/// A horizontally scrollable bar of filter chips.
///
/// Parameters control which chip groups are visible so the same widget works
/// on the Dashboard (all filters), Accounts (date only), and Goals (date
/// + goal status) screens.
class FilterChipBar extends StatelessWidget {
  /// Which groups of filter chips to display.
  final Set<FilterType> availableFilters;

  /// The current active filter configuration.
  final FilterConfig currentFilter;
  final bool transactionFiltersFirst;
  final Map<String, String>? transactionLabels;
  final bool wrapChips;
  final bool includeCompletedStatus;
  final bool showClearAll;

  /// Called when any chip is tapped and the filter changes.
  final ValueChanged<FilterConfig> onFilterChanged;

  /// Called when the "Custom" date chip needs a date-range picker.
  final Future<DateTimeRange?> Function()? onPickCustomDateRange;

  const FilterChipBar({
    super.key,
    required this.availableFilters,
    required this.currentFilter,
    required this.onFilterChanged,
    this.transactionFiltersFirst = false,
    this.transactionLabels,
    this.onPickCustomDateRange,
    this.wrapChips = false,
    this.includeCompletedStatus = true,
    this.showClearAll = true,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final chips = <Widget>[];

    // ── Date-range presets ──
    if (availableFilters.contains(FilterType.dateRange)) {
      for (final preset in DateRangePreset.values) {
        final isSelected = currentFilter.activePreset == preset;
        chips.add(
          Padding(
            padding: const EdgeInsets.only(right: DesignTokens.spacingXs),
            child: FilterChip(
              label: Text(preset.label),
              selected: isSelected,
              onSelected: (_) => _onDatePresetTapped(preset),
              labelStyle: theme.textTheme.bodySmall?.copyWith(
                color: isSelected
                    ? theme.colorScheme.onPrimary
                    : theme.colorScheme.onSurface,
                fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
              ),
              selectedColor: theme.colorScheme.primary,
              checkmarkColor: theme.colorScheme.onPrimary,
              backgroundColor: theme.colorScheme.surface,
              side: BorderSide(
                color: isSelected
                    ? theme.colorScheme.primary
                    : theme.colorScheme.outline.withOpacity(0.3),
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(DesignTokens.chipRadius),
              ),
              materialTapTargetSize: MaterialTapTargetSize.padded,
            ),
          ),
        );
      }
    }

    // ── Transaction type chips ──
    if (availableFilters.contains(FilterType.transactionType)) {
      final dateChips = transactionFiltersFirst ? [...chips] : <Widget>[];
      if (transactionFiltersFirst) chips.clear();
      if (chips.isNotEmpty) {
        chips.add(_divider(context));
      }
      for (final type in ['credit', 'debit']) {
        final isSelected = currentFilter.transactionType == type;
        chips.add(
          Padding(
            padding: const EdgeInsets.only(right: DesignTokens.spacingXs),
            child: FilterChip(
              label: Text(transactionLabels?[type] ??
                  (type == 'credit' ? 'Credit' : 'Debit')),
              selected: isSelected,
              onSelected: (_) {
                onFilterChanged(currentFilter.copyWith(
                  transactionType: () => isSelected ? null : type,
                ));
              },
              avatar: Icon(
                type == 'credit'
                    ? Icons.arrow_upward_rounded
                    : Icons.arrow_downward_rounded,
                size: 14,
                color: isSelected
                    ? theme.colorScheme.onPrimary
                    : (type == 'credit' ? Colors.green : Colors.red),
              ),
              labelStyle: theme.textTheme.bodySmall?.copyWith(
                color: isSelected
                    ? theme.colorScheme.onPrimary
                    : theme.colorScheme.onSurface,
                fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
              ),
              selectedColor: theme.colorScheme.primary,
              checkmarkColor: theme.colorScheme.onPrimary,
              backgroundColor: theme.colorScheme.surface,
              side: BorderSide(
                color: isSelected
                    ? theme.colorScheme.primary
                    : theme.colorScheme.outline.withOpacity(0.3),
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(DesignTokens.chipRadius),
              ),
              showCheckmark: false,
              materialTapTargetSize: MaterialTapTargetSize.padded,
            ),
          ),
        );
      }
      if (dateChips.isNotEmpty) {
        chips.add(_divider(context));
        chips.addAll(dateChips);
      }
    }

    // ── Goal status chips ──
    if (availableFilters.contains(FilterType.goalStatus)) {
      if (chips.isNotEmpty) {
        chips.add(_divider(context));
      }
      for (final status in [
        'active', if (includeCompletedStatus) 'completed', 'archived'
      ]) {
        final isSelected = currentFilter.goalStatus == status;
        chips.add(
          Padding(
            padding: const EdgeInsets.only(right: DesignTokens.spacingXs),
            child: FilterChip(
              label: Text(status[0].toUpperCase() + status.substring(1)),
              selected: isSelected,
              onSelected: (_) {
                onFilterChanged(currentFilter.copyWith(
                  goalStatus: () => isSelected ? null : status,
                ));
              },
              labelStyle: theme.textTheme.bodySmall?.copyWith(
                color: isSelected
                    ? theme.colorScheme.onPrimary
                    : theme.colorScheme.onSurface,
                fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
              ),
              selectedColor: theme.colorScheme.primary,
              checkmarkColor: theme.colorScheme.onPrimary,
              backgroundColor: theme.colorScheme.surface,
              side: BorderSide(
                color: isSelected
                    ? theme.colorScheme.primary
                    : theme.colorScheme.outline.withOpacity(0.3),
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(DesignTokens.chipRadius),
              ),
              materialTapTargetSize: MaterialTapTargetSize.padded,
            ),
          ),
        );
      }
    }

    // ── Clear all chip ──
    if (showClearAll && !currentFilter.isEmpty) {
      chips.add(
        Padding(
          padding: const EdgeInsets.only(left: DesignTokens.spacingXs),
          child: ActionChip(
            label: const Text('Clear all'),
            avatar: Icon(Icons.close_rounded,
                size: 14, color: theme.colorScheme.error),
            onPressed: () => onFilterChanged(FilterConfig.empty),
            labelStyle: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w500,
            ),
            backgroundColor: theme.colorScheme.surface,
            side: BorderSide(
              color: theme.colorScheme.error.withOpacity(0.3),
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(DesignTokens.chipRadius),
            ),
            materialTapTargetSize: MaterialTapTargetSize.padded,
          ),
        ),
      );
    }

    if (wrapChips) return Wrap(spacing: 4, runSpacing: 4, children: chips);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(
        horizontal: DesignTokens.spacingL,
        vertical: DesignTokens.spacingXs,
      ),
      child: Row(children: chips),
    );
  }

  // ── Helpers ──────────────────────────────────────────────────────

  void _onDatePresetTapped(DateRangePreset preset) async {
    if (currentFilter.activePreset == preset) {
      // Deselect
      onFilterChanged(currentFilter.copyWith(
        dateRange: () => null,
        activePreset: () => null,
      ));
      return;
    }

    if (preset == DateRangePreset.custom) {
      if (onPickCustomDateRange != null) {
        final range = await onPickCustomDateRange!();
        if (range != null) {
          onFilterChanged(currentFilter.copyWith(
            dateRange: () => range,
            activePreset: () => DateRangePreset.custom,
          ));
        }
      }
      return;
    }

    onFilterChanged(currentFilter.copyWith(
      dateRange: () => preset.toDateRange(),
      activePreset: () => preset,
    ));
  }

  Widget _divider(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: DesignTokens.spacingXs),
      child: SizedBox(
        height: 24,
        child: VerticalDivider(
          width: 1,
          thickness: 1,
          color: Theme.of(context).colorScheme.outline.withOpacity(0.2),
        ),
      ),
    );
  }
}
