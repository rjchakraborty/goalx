import 'package:flutter/material.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/controllers/user_profile_controller.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/search_filter.dart';
import 'package:goal_x/screens/account_creation_screen.dart';
import 'package:goal_x/services/account_allocation_service.dart';
import 'package:goal_x/services/account_maturity_service.dart';
import 'package:goal_x/services/feature_flags_service.dart';
import 'package:goal_x/services/local_search_service.dart';
import 'package:goal_x/theme/account_colors.dart';
import 'package:goal_x/theme/app_icons.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';
import 'package:goal_x/theme/text_style_manager.dart';
import 'package:goal_x/widgets/empty_state_widget.dart';
import 'package:goal_x/widgets/goalx_avatar_art.dart';
import 'package:goal_x/widgets/search_filter_header.dart';
import 'package:goal_x/utils/responsive_utils.dart';
import 'account_details_screen.dart';

class AccountsScreen extends StatefulWidget {
  const AccountsScreen({super.key});

  @override
  State<AccountsScreen> createState() => _AccountsScreenState();
}

class _AccountsScreenState extends State<AccountsScreen> {
  // ScrollController for auto-scroll to newly created account
  final ScrollController _scrollController = ScrollController();
  final _tabIndex = 0.obs;
  final _searchQuery = ''.obs;
  final Set<String> _unarchivingUuids = {};
  Worker? _accountAddedWorker;

  @override
  void initState() {
    super.initState();
    // Listen for new accounts added
    _accountAddedWorker = ever(AccountController.to.accountAddedCount, (_) {
      _scrollToNewAccount();
    });
  }

  @override
  void dispose() {
    _accountAddedWorker?.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  /// Scroll to the newly added account
  void _scrollToNewAccount() {
    final lastUuid = AccountController.to.lastAddedAccountUuid;
    if (lastUuid == null) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;

      final accounts = AccountController.to.accounts;
      final groupedAccounts = _groupAccountsByType(accounts);
      final accountTypes = groupedAccounts.keys.toList();

      // Calculate the scroll position by counting items before the target account
      int itemsBefore = 0;
      bool found = false;

      for (final type in accountTypes) {
        itemsBefore++; // Count the type header
        final accountsOfType = groupedAccounts[type]!;
        for (final account in accountsOfType) {
          if (account.uuid == lastUuid) {
            found = true;
            break;
          }
          itemsBefore++;
        }
        if (found) break;
      }

      if (found) {
        // Estimate position: header ~40px, card ~80px
        final estimatedPosition = (itemsBefore * 72.0)
            .clamp(0.0, _scrollController.position.maxScrollExtent);
        _scrollController.animateTo(
          estimatedPosition,
          duration: const Duration(milliseconds: 400),
          curve: Curves.easeOut,
        );
      }
    });
  }

  // Helper method to group accounts by type
  Map<String, List<Account>> _groupAccountsByType(List<Account> accounts) {
    final groupedAccounts = <String, List<Account>>{};

    for (var account in accounts) {
      final type = account.accountType;
      if (!groupedAccounts.containsKey(type)) {
        groupedAccounts[type] = [];
      }
      groupedAccounts[type]!.add(account);
    }

    return groupedAccounts;
  }

  @override
  Widget build(BuildContext context) {
    // Get theme colors for consistent usage
    final colorScheme = Theme.of(context).colorScheme;

    return Column(
      children: [
        SearchFilterHeader(
          searchScope: SearchScope.accountsOnly,
          searchHint: 'Search accounts\u2026',
          showResults: false,
          filtersInSheet: true,
          includeCompletedStatus: false,
          initialFilter: const FilterConfig(goalStatus: 'active'),
          availableFilters: const {FilterType.goalStatus},
          onFilterChanged: (filter) =>
              _tabIndex.value = filter.goalStatus == 'archived' ? 1 : 0,
          onQueryChanged: (query) => _searchQuery.value = query.trim(),
        ),
        Expanded(
          child: Obx(() {
            final archived = _tabIndex.value == 1;
            final accounts = archived
                ? AccountController.to.archivedAccounts
                : AccountController.to.accounts;
            final query = _searchQuery.value.toLowerCase();
            final matchingAccounts = query.isEmpty
                ? accounts.toList()
                : accounts
                    .where(
                        (account) => account.name.toLowerCase().contains(query))
                    .toList();
            final syncState =
                UserProfileController.to.initialFinancePresentationState;
            return _buildAccountsList(
              matchingAccounts,
              archived: archived,
              colorScheme: colorScheme,
              syncState: syncState,
            );
          }),
        ),
      ],
    );
  }

  Widget _buildAccountsList(
    List<Account> accounts, {
    required bool archived,
    required ColorScheme colorScheme,
    required InitialFinanceSyncState syncState,
  }) {
    final groupedAccounts = _groupAccountsByType(accounts);
    final accountTypes = groupedAccounts.keys.toList();
    final showCashSummary = !archived &&
        accounts.isNotEmpty &&
        GoalXFeatureFlags.isEnabled(GoalXFeatureFlag.freeCashGuard);

    return RefreshIndicator(
      onRefresh: () async => await AccountController.to.fetchAccounts(),
      child: accounts.isEmpty
          ? ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                SizedBox(
                  height: 420,
                  child: syncState == InitialFinanceSyncState.pending
                      ? _buildSyncingState()
                      : syncState == InitialFinanceSyncState.failed
                          ? _buildSyncErrorState()
                          : _searchQuery.value.isNotEmpty
                              ? Semantics(
                                  container: true,
                                  identifier: 'search-no-results',
                                  child: Center(
                                    child: Padding(
                                      padding: const EdgeInsets.all(16),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const GoalXAvatarArt(
                                            mood: GoalXAvatarMood.searching,
                                            size: Size(84, 64),
                                          ),
                                          const SizedBox(height: 8),
                                          Text(
                                            'No results for "${_searchQuery.value}"',
                                            textAlign: TextAlign.center,
                                            style: Theme.of(context).textTheme.bodyMedium,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                )
                              : _buildEmptyState(archived: archived),
                ),
              ],
            )
          : ListView.builder(
              controller: archived ? null : _scrollController,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.only(bottom: 16),
              itemCount: accountTypes.length + (showCashSummary ? 1 : 0),
              itemBuilder: (context, index) {
                if (showCashSummary && index == 0) {
                  return _buildPortfolioAllocationHeader(
                    context,
                    accounts,
                  );
                }
                final typeIndex = showCashSummary ? index - 1 : index;
                final type = accountTypes[typeIndex];
                final accountsOfType = groupedAccounts[type]!;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                      child: Text(
                        AccountController.to.getNameFromType(type),
                        style: TextStyleManager.subtitleStyle(context).copyWith(
                          fontWeight: FontWeight.bold,
                          color: colorScheme.onSurface,
                        ),
                      ),
                    ),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final columns = ResponsiveUtils.isDesktop(context) &&
                                constraints.maxWidth >= 760
                            ? 2
                            : 1;
                        final width = columns == 1
                            ? constraints.maxWidth
                            : (constraints.maxWidth - 8) / 2;
                        return Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: accountsOfType
                              .map(
                                (account) => SizedBox(
                                  width: width,
                                  child: _buildAccountCard(
                                    context,
                                    account,
                                    archived: archived,
                                  ),
                                ),
                              )
                              .toList(growable: false),
                        );
                      },
                    ),
                  ],
                );
              },
            ),
    );
  }

  Widget _buildEmptyState({required bool archived}) {
    return EmptyStateWidget(
      title: archived ? 'No Archived Accounts' : 'No Accounts Yet',
      showFriendlyExpression:
          !archived && AccountController.to.archivedAccounts.isEmpty,
      artwork:
          archived ? EmptyStateArtwork.archive : EmptyStateArtwork.accounts,
      animateArtwork: !archived &&
          AccountController.to.accounts.isEmpty &&
          UserProfileController.to.initialFinancePresentationState ==
              InitialFinanceSyncState.idle,
      message: archived
          ? 'Accounts you archive will stay recoverable here.'
          : 'Create your first account to start tracking your savings and investments.',
      icon: archived
          ? Icons.archive_outlined
          : Icons.account_balance_wallet_outlined,
      onActionPressed: archived ? null : _openAccountCreation,
      actionLabel: archived ? null : 'Create Account',
      showQuote: !archived,
    );
  }

  Widget _buildSyncingState() {
    return const Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircularProgressIndicator(),
          SizedBox(height: 16),
          Text('Syncing saved accounts…'),
        ],
      ),
    );
  }

  Widget _buildSyncErrorState() {
    return EmptyStateWidget(
      title: 'Accounts could not sync',
      message: 'Check your connection and try again.',
      icon: Icons.cloud_off_rounded,
      showQuote: false,
      actionLabel: 'Retry sync',
      onActionPressed: () => UserProfileController.to.retryInitialFinanceSync(),
    );
  }

  Future<void> _openAccountCreation() async {
    final created = await Get.to<bool>(() => const AccountCreationScreen());
    if (created == true && mounted) {
      await AccountController.to.fetchAccounts();
    }
  }

  Widget _buildAccountCard(
    BuildContext context,
    Account account, {
    required bool archived,
  }) {
    // Get theme-based colors
    final colorScheme = Theme.of(context).colorScheme;
    final accountColors = Theme.of(context).extension<AccountColors>();
    final accountColor = accountColors?.getColorForType(account.accountType) ??
        colorScheme.primary;

    // Get appropriate icon for the account type
    final accountIcon = GoalXIcons.accountType(account.accountType);

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      // Elevation and shape handled by theme
      // Color handled by theme (surface)
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: CircleAvatar(
          backgroundColor: Theme.of(context).colorScheme.surface,
          foregroundColor: accountColor,
          child: Icon(accountIcon, color: accountColor),
        ),
        title: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            Text(
              account.name,
              style: TextStyleManager.bodyStyle(context).copyWith(
                fontWeight: FontWeight.w600,
                color: colorScheme.onSurface,
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                borderRadius: BorderRadius.circular(4),
                border:
                    Border.all(color: Theme.of(context).colorScheme.outline),
              ),
              child: Text(
                AccountController.to.getNameFromType(account.accountType),
                style: TextStyleManager.captionStyle(context).copyWith(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: accountColor,
                ),
              ),
            ),
          ],
        ),
        subtitle: Obx(() {
          final currencySymbol =
              HomeController.to.selectedCurrency.value?.symbol ?? '\$';
          String subtitle =
              'Balance: $currencySymbol${account.currentBalance.toStringAsFixed(2)}';
          if (account.goalAvailability == GoalAvailability.trackingOnly.name) {
            subtitle += ' | Tracking only';
          }
          if (!archived &&
              GoalXFeatureFlags.isEnabled(GoalXFeatureFlag.freeCashGuard) &&
              Get.isRegistered<GoalController>() &&
              Get.isRegistered<TransactionController>()) {
            final summary = AccountAllocationService.summarize(
              accounts: [account],
              goals: GoalController.to.goals,
              transactions: TransactionController.to.transactions,
            ).byAccountUuid[account.uuid];
            if (summary != null && summary.goalAllocated > 0) {
              subtitle += summary.isOverAllocated
                  ? ' · Over-allocated by $currencySymbol${summary.overAllocatedBy.toStringAsFixed(0)}'
                  : ' · In goals: $currencySymbol${summary.goalAllocated.toStringAsFixed(0)} · Free: $currencySymbol${summary.unallocatedFreeCash.toStringAsFixed(0)}';
            }
          }
          if (!archived) {
            final maturityInfo =
                AccountMaturityService.evaluate(account, DateTime.now());
            if (maturityInfo.summaryBadge != null) {
              subtitle += '\n${maturityInfo.summaryBadge!}';
            }
          }
          return Text(
            subtitle,
            style: TextStyleManager.captionStyle(context).copyWith(
              color: colorScheme.onSurface.withValues(alpha: 0.7),
            ),
          );
        }),
        trailing: archived
            ? Semantics(
                button: true,
                label: 'Unarchive ${account.name}',
                child: IconButton(
                  icon: _unarchivingUuids.contains(account.uuid)
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.unarchive_rounded),
                  tooltip: 'Unarchive ${account.name}',
                  onPressed: _unarchivingUuids.contains(account.uuid)
                      ? null
                      : () => _unarchiveAccount(account),
                ),
              )
            : Icon(
                Icons.chevron_right_rounded,
                color: colorScheme.onSurface.withValues(alpha: 0.7),
              ),
        onTap: () {
          // Navigate to account details/edit screen
          Get.to(() => AccountDetailsScreen(account: account));
        },
      ),
    );
  }

  Future<void> _unarchiveAccount(Account account) async {
    setState(() => _unarchivingUuids.add(account.uuid));
    try {
      await AccountController.to.unarchiveAccount(account);
      if (!mounted) return;
      CommonUtils.showCommonToast(
        'Account unarchived',
        '"${account.name}" is active again.',
      );
    } catch (error) {
      if (!mounted) return;
      CommonUtils.showCommonToast(
        'Account not unarchived',
        'Please try again.',
      );
    } finally {
      if (mounted) setState(() => _unarchivingUuids.remove(account.uuid));
    }
  }

  Widget _buildPortfolioAllocationHeader(
    BuildContext context,
    List<Account> accounts,
  ) {
    if (!Get.isRegistered<GoalController>() ||
        !Get.isRegistered<TransactionController>()) {
      return const SizedBox.shrink();
    }
    return Obx(() {
      final symbol = HomeController.to.selectedCurrency.value?.symbol ?? '₹';
      final summary = AccountAllocationService.summarize(
        accounts: accounts,
        goals: GoalController.to.goals,
        transactions: TransactionController.to.transactions,
      );
      final infoColors = InteractionStateColors.of(context);
      final bg = summary.hasOverAllocation
          ? Theme.of(context).colorScheme.errorContainer
          : infoColors.informationBackground;
      final fg = summary.hasOverAllocation
          ? Theme.of(context).colorScheme.onErrorContainer
          : infoColors.informationForeground;

      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Container(
          key: const ValueKey('accounts-free-cash-summary'),
          padding: const EdgeInsets.all(DesignTokens.spacingM),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(DesignTokens.cardRadius),
            border: Border.all(
              color: summary.hasOverAllocation
                  ? Theme.of(context).colorScheme.error.withValues(alpha: 0.35)
                  : infoColors.informationBorder,
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: _AllocationMetric(
                  label: 'Total',
                  value: '$symbol${summary.totalBalance.toStringAsFixed(0)}',
                  color: fg,
                ),
              ),
              Expanded(
                child: _AllocationMetric(
                  label: 'In goals',
                  value: '$symbol${summary.totalAllocated.toStringAsFixed(0)}',
                  color: fg,
                ),
              ),
              Expanded(
                child: _AllocationMetric(
                  label: 'Free cash',
                  value: '$symbol${summary.totalFreeCash.toStringAsFixed(0)}',
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      );
    });
  }
}

class _AllocationMetric extends StatelessWidget {
  const _AllocationMetric({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(color: color),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: Theme.of(context).textTheme.titleSmall?.copyWith(
                color: color,
                fontWeight: FontWeight.w700,
              ),
        ),
      ],
    );
  }
}
