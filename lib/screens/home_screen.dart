import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/user_profile_controller.dart';
import 'package:goal_x/services/feature_flags_service.dart';
import 'package:goal_x/services/funnel_telemetry_service.dart';
import 'package:goal_x/services/notification_service.dart';
import 'account_creation_screen.dart';
import 'accounts_screen.dart';
import 'dashboard_screen.dart';
import 'goal_creation_screen.dart';
import 'goal_details_screen.dart';
import 'guided_setup_screen.dart';
import 'plan_screen.dart';
import 'settings_screen.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/app_icons.dart';
import 'package:goal_x/widgets/common_title_bar.dart';
import 'package:goal_x/widgets/profile_header.dart';
import 'package:goal_x/utils/responsive_utils.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:goal_x/storage/storage_manager.dart';
import 'package:goal_x/widgets/premium/premium_auth_gate_sheet.dart';
import 'package:goal_x/widgets/premium/premium_widgets.dart';
import 'package:goal_x/widgets/saathi_mark.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_navigation.dart';
import 'package:goal_x/modules/ai_chatbot/utils/chatbot_access_policy.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  // Nav bar index (0=Dashboard, 1=Plan, 2=Sara push, 3=Accounts)
  int _navIndex = 0;
  Worker? _notificationGoalWorker;
  Worker? _firstRunSetupWorker;
  bool _openingNotificationGoal = false;
  bool _guidedSetupOffered = false;
  bool _sawPendingSync = false;
  VoidCallback? _releaseSaraNavigation;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _releaseSaraNavigation?.call();
    final route = ModalRoute.of(context);
    final navigator = Navigator.of(context);
    _releaseSaraNavigation =
        SaraHomeNavigation.instance.register((destination) {
      if (!mounted || route == null || !route.isActive || !navigator.mounted) {
        return false;
      }
      if (destination == SaraHomeDestination.settings) {
        navigator.popUntil((candidate) => identical(candidate, route));
        navigator.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => const SettingsScreen(showAppBar: true),
          ),
        );
        return true;
      }
      final index = switch (destination) {
        SaraHomeDestination.dashboard => 0,
        SaraHomeDestination.plan => 1,
        SaraHomeDestination.accounts => 3,
        SaraHomeDestination.settings => 0,
      };
      setState(() => _navIndex = index);
      navigator.popUntil((candidate) => identical(candidate, route));
      return route.isCurrent;
    });
  }

  @override
  void initState() {
    super.initState();
    if (Get.isRegistered<NotificationService>()) {
      _notificationGoalWorker = ever(
        NotificationService.to.pendingGoalUuid,
        (_) => _schedulePendingGoalOpen(),
      );
      _schedulePendingGoalOpen();
    }
    if (Get.isRegistered<UserProfileController>()) {
      if (UserProfileController.to.initialFinanceSyncState.value ==
          InitialFinanceSyncState.pending) {
        _sawPendingSync = true;
      }
      _firstRunSetupWorker = ever(
        UserProfileController.to.initialFinanceSyncState,
        (state) {
          if (state == InitialFinanceSyncState.pending) {
            _sawPendingSync = true;
          }
          _maybeOfferGuidedSetup();
        },
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _maybeOfferGuidedSetup();
      });
    }
  }

  @override
  void dispose() {
    _releaseSaraNavigation?.call();
    _notificationGoalWorker?.dispose();
    _firstRunSetupWorker?.dispose();
    super.dispose();
  }

  void _maybeOfferGuidedSetup() {
    if (!mounted || _guidedSetupOffered) return;
    if (!GoalXFeatureFlags.isEnabled(GoalXFeatureFlag.guidedSetup)) return;
    if (!Get.isRegistered<UserProfileController>() ||
        !Get.isRegistered<GoalController>() ||
        !Get.isRegistered<AccountController>()) {
      return;
    }
    if (!_sawPendingSync ||
        UserProfileController.to.initialFinanceSyncState.value !=
            InitialFinanceSyncState.idle ||
        UserProfileController.to.currentUserProfile.value == null) {
      return;
    }
    if (StorageManager().isOnboardingCompleted()) return;
    if (GoalController.to.goals.isNotEmpty ||
        AccountController.to.accounts.isNotEmpty) {
      return;
    }
    _guidedSetupOffered = true;
    Get.to(() => const GuidedSetupScreen());
  }

  void _schedulePendingGoalOpen() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _openPendingNotificationGoal();
    });
  }

  Future<void> _openPendingNotificationGoal() async {
    if (_openingNotificationGoal || !Get.isRegistered<NotificationService>()) {
      return;
    }
    final goalUuid = NotificationService.to.takePendingGoalUuid();
    if (goalUuid == null) return;
    _openingNotificationGoal = true;
    try {
      final goal = await DBHelper.mInstance.getGoalByUuid(goalUuid);
      if (!mounted) return;
      if (goal == null || goal.deletedAt != null) {
        CommonUtils.showCommonToast(
          'Goal unavailable',
          'This recurring goal is no longer available.',
        );
        return;
      }
      await Get.to(() => GoalDetailsScreen(goal: goal));
    } finally {
      _openingNotificationGoal = false;
      if (NotificationService.to.pendingGoalUuid.value != null) {
        _schedulePendingGoalOpen();
      }
    }
  }

  // Pages in the IndexedStack (3 — Sara AI Chat is a push route)
  late final List<Widget> _pages = [
    const DashboardScreen(),
    PlanScreen(onOpenSara: _openChatbot),
    const AccountsScreen(),
  ];

  // Maps nav-bar index → IndexedStack index.
  // Index 2 (Sara AI Chat) has no stack page — handled via push.
  int get _stackIndex {
    if (_navIndex == 0) return 0; // Dashboard
    if (_navIndex == 1) return 1; // Plan
    return 2; // Accounts (navIndex 3)
  }

  // Display titles keyed by nav index
  String get _currentTitle {
    switch (_navIndex) {
      case 0:
        return 'Dashboard';
      case 1:
        return 'Plan';
      case 3:
        return 'Accounts';
      default:
        return 'Dashboard';
    }
  }

  // Nav bar item definitions (4 items)
  static final _navItems = [
    const _NavItem('Dashboard',
        icon: GoalXIcons.dashboard, selectedIcon: GoalXIcons.dashboardSelected),
    const _NavItem('Plan',
        icon: GoalXIcons.plan, selectedIcon: GoalXIcons.planSelected),
    const _NavItem.saathi(),
    const _NavItem('Accounts',
        icon: GoalXIcons.accounts, selectedIcon: GoalXIcons.accountsSelected),
  ];

  void _onNavTapped(int index) {
    if (index == 2) {
      // AI Chat — push the chatbot screen, don't switch tab
      _openChatbot();
      return;
    }
    if (index == 1) {
      FunnelTelemetryService.instance.track(FunnelEvent.planTabOpened);
    }
    setState(() => _navIndex = index);
  }

  Future<void> _onFabPressed() async {
    if (_navIndex == 3) {
      final created = await Get.to<bool>(() => const AccountCreationScreen());
      if (created == true && Get.isRegistered<AccountController>()) {
        // Reload only after the creation route has fully returned. A startup
        // cloud merge can overlap the local write while this tab is covered;
        // the resumed Accounts view must always reflect the persisted box.
        await AccountController.to.fetchAccounts();
      }
    } else {
      Get.to(() => GoalCreationScreen(key: UniqueKey()));
    }
  }

  void _toggleTheme() {
    final nextMode = Theme.of(context).brightness == Brightness.dark
        ? ThemeMode.light
        : ThemeMode.dark;
    StorageManager().setThemeMode(nextMode);
    Get.changeThemeMode(nextMode);
  }

  void _openChatbot({String? initialPrompt}) {
    final user = FirebaseController.to.firebaseUser.value;
    final canUseChatbot = ChatbotAccessPolicy.canUseChatbot(
      isReleaseMode: kReleaseMode,
      hasUser: user != null,
      isAnonymous: user?.isAnonymous ?? true,
    );
    if (!canUseChatbot) {
      final theme = Theme.of(context);
      Get.bottomSheet(
        const PremiumAuthGateSheet(
          title: 'Sign in to meet Sara',
          subtitle:
              'Sign in to sync your personal money companion and GoalX records across devices.',
        ),
        isScrollControlled: true,
        backgroundColor: theme.colorScheme.surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
      );
      return;
    }
    Get.toNamed('/sara', arguments: initialPrompt);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primaryColor = theme.primaryColor;
    final selectedNavigationColor =
        theme.bottomNavigationBarTheme.selectedItemColor ??
            theme.colorScheme.secondary;
    final isMobile = ResponsiveUtils.isMobile(context);
    final isTablet = ResponsiveUtils.isTablet(context);
    final isDesktop = ResponsiveUtils.isDesktop(context);
    final keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;

    return Scaffold(
      appBar: isMobile ? CommonTitleBar(title: _currentTitle) : null,
      body: SafeArea(
        bottom: !isMobile,
        child: Row(
          children: [
            if (isDesktop)
              _buildDesktopNavigation(
                context,
                primaryColor,
                selectedNavigationColor,
              ),
            if (isTablet)
              _buildTabletNavigation(context, selectedNavigationColor),
            Expanded(
              child: Column(
                children: [
                  if (!isMobile)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 24, vertical: 16),
                      decoration: BoxDecoration(
                        color: Theme.of(context).appBarTheme.backgroundColor,
                        border: Border(
                          bottom: BorderSide(
                            color: Theme.of(context).dividerColor,
                            width: 1,
                          ),
                        ),
                      ),
                      child: Row(
                        children: [
                          Text(
                            _currentTitle,
                            style: Theme.of(context)
                                .textTheme
                                .headlineSmall
                                ?.copyWith(
                                  fontWeight: FontWeight.bold,
                                ),
                          ),
                        ],
                      ),
                    ),
                  Expanded(
                    child: Center(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: ResponsiveUtils.getMaxContentWidth(context),
                        ),
                        child: Padding(
                          key: const ValueKey('home-tab-content-clearance'),
                          padding: EdgeInsets.only(
                            bottom: isMobile && !keyboardVisible
                                ? DesignTokens.minTouchTarget
                                : 0,
                          ),
                          child: IndexedStack(
                            index: _stackIndex,
                            children: List.generate(
                              _pages.length,
                              (index) => TickerMode(
                                enabled: index == _stackIndex,
                                child: _pages[index],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      // Center-docked FAB
      floatingActionButton: isMobile && !keyboardVisible
          ? FloatingActionButton(
              heroTag: null,
              onPressed: _onFabPressed,
              tooltip: _navIndex == 3 ? 'Add account' : 'Create goal',
              shape: const CircleBorder(),
              elevation: 4,
              child: const Icon(Icons.add_rounded),
            )
          : null,
      floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
      bottomNavigationBar: isMobile
          ? SafeArea(
              top: false,
              maintainBottomViewPadding: true,
              child: _buildMobileBottomNav(
                context,
                selectedNavigationColor,
              ),
            )
          : null,
    );
  }

  // ── Mobile bottom navigation with notch ──────────────────────────
  Widget _buildMobileBottomNav(BuildContext context, Color primaryColor) {
    final inactiveColor = Theme.of(context).colorScheme.onSurfaceVariant;

    return BottomAppBar(
      shape: const CircularNotchedRectangle(),
      notchMargin: 8.0,
      elevation: DesignTokens.elevationMedium,
      shadowColor: Theme.of(context).colorScheme.shadow.withValues(alpha: 0.16),
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      child: Row(
        children: [
          Expanded(
            child: _buildNavDestination(0, primaryColor, inactiveColor),
          ),
          Expanded(
            child: _buildNavDestination(1, primaryColor, inactiveColor),
          ),
          const SizedBox(width: 64),
          Expanded(
            child: _buildNavDestination(2, primaryColor, inactiveColor),
          ),
          Expanded(
            child: _buildNavDestination(3, primaryColor, inactiveColor),
          ),
        ],
      ),
    );
  }

  Widget _buildNavDestination(
    int index,
    Color activeColor,
    Color inactiveColor,
  ) {
    final isSelected = _navIndex == index;
    final item = _navItems[index];
    final color = isSelected ? activeColor : inactiveColor;

    return Semantics(
      button: true,
      selected: isSelected,
      label: item.label,
      child: Tooltip(
        message: item.label,
        excludeFromSemantics: true,
        child: InkWell(
          onTap: () => _onNavTapped(index),
          borderRadius: BorderRadius.circular(DesignTokens.radius),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: DesignTokens.minTouchTarget,
            ),
            child: ExcludeSemantics(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AnimatedContainer(
                    duration: DesignTokens.durationFast,
                    width: 36,
                    height: 28,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: isSelected
                          ? activeColor.withValues(alpha: 0.10)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(
                        DesignTokens.radiusFull,
                      ),
                    ),
                    child: _buildNavigationIcon(
                      item,
                      isSelected: isSelected,
                      color: color,
                      size: DesignTokens.iconSizeLarge,
                    ),
                  ),
                  MediaQuery.withClampedTextScaling(
                    minScaleFactor: 1,
                    maxScaleFactor: 1.1,
                    child: Text(
                      item.label,
                      maxLines: 1,
                      overflow: TextOverflow.fade,
                      softWrap: false,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: color,
                            fontSize: 10,
                            fontWeight:
                                isSelected ? FontWeight.w600 : FontWeight.w500,
                          ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ── Tablet navigation rail ───────────────────────────────────────
  Widget _buildTabletNavigation(BuildContext context, Color primaryColor) {
    return NavigationRail(
      leading: Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: FloatingActionButton.small(
          onPressed: _onFabPressed,
          tooltip: _navIndex == 3 ? 'Add account' : 'Create goal',
          child: Icon(_navIndex == 3
              ? Icons.account_balance_rounded
              : Icons.add_rounded),
        ),
      ),
      selectedIndex: _navIndex,
      onDestinationSelected: _onNavTapped,
      labelType: NavigationRailLabelType.all,
      backgroundColor: Theme.of(context).colorScheme.surface,
      selectedIconTheme: IconThemeData(color: primaryColor, size: 24),
      unselectedIconTheme: IconThemeData(
          color: Theme.of(context).colorScheme.onSurfaceVariant, size: 24),
      selectedLabelTextStyle: TextStyle(
          color: primaryColor, fontWeight: FontWeight.w600, fontSize: 12),
      unselectedLabelTextStyle: TextStyle(
          color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12),
      groupAlignment: 0.0,
      destinations: _navItems.map((item) {
        return NavigationRailDestination(
          icon: _buildNavigationIcon(
            item,
            isSelected: false,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            size: 24,
          ),
          selectedIcon: _buildNavigationIcon(
            item,
            isSelected: true,
            color: primaryColor,
            size: 24,
          ),
          label: Text(item.label),
        );
      }).toList(),
    );
  }

  // ── Desktop sidebar ──────────────────────────────────────────────
  Widget _buildDesktopNavigation(
    BuildContext context,
    Color primaryColor,
    Color selectedNavigationColor,
  ) {
    final surfaceColor = Theme.of(context).colorScheme.surface;

    return Container(
      width: 260,
      color: surfaceColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // App branding
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 32, 20, 24),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: primaryColor,
                    borderRadius: BorderRadius.circular(DesignTokens.radius),
                    boxShadow: [
                      BoxShadow(
                        color: primaryColor.withValues(alpha: 0.3),
                        blurRadius: 12,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Icon(
                    GoalXIcons.goal,
                    color: Theme.of(context).colorScheme.onPrimary,
                    size: 24,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'GoalX',
                    maxLines: 1,
                    overflow: TextOverflow.fade,
                    softWrap: false,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          letterSpacing: -0.5,
                        ),
                  ),
                ),
                IconButton(
                  key: const ValueKey('desktop-profile-action'),
                  onPressed: () => showProfileSheet(context),
                  tooltip: 'Profile',
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints.tightFor(
                    width: DesignTokens.minTouchTarget,
                    height: DesignTokens.minTouchTarget,
                  ),
                  icon: const Icon(
                    Icons.account_circle_outlined,
                    size: DesignTokens.iconSizeMedium,
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  key: const ValueKey('desktop-theme-toggle'),
                  onPressed: _toggleTheme,
                  tooltip: Theme.of(context).brightness == Brightness.dark
                      ? 'Use light theme'
                      : 'Use dark theme',
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints.tightFor(
                    width: DesignTokens.minTouchTarget,
                    height: DesignTokens.minTouchTarget,
                  ),
                  icon: Icon(
                    Theme.of(context).brightness == Brightness.dark
                        ? Icons.light_mode_outlined
                        : Icons.dark_mode_outlined,
                    size: DesignTokens.iconSizeMedium,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Navigation items
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: _navItems.length,
              itemBuilder: (context, index) {
                final isSelected = _navIndex == index;
                final item = _navItems[index];
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: () => _onNavTapped(index),
                      borderRadius: BorderRadius.circular(DesignTokens.radius),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 12),
                        decoration: BoxDecoration(
                          color: isSelected
                              ? selectedNavigationColor.withValues(alpha: 0.1)
                              : Colors.transparent,
                          borderRadius:
                              BorderRadius.circular(DesignTokens.radius),
                        ),
                        child: Row(
                          children: [
                            _buildNavigationIcon(
                              item,
                              isSelected: isSelected,
                              color: isSelected
                                  ? selectedNavigationColor
                                  : Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                              size: 22,
                            ),
                            const SizedBox(width: 16),
                            Text(
                              item.label,
                              style: TextStyle(
                                color: isSelected
                                    ? selectedNavigationColor
                                    : Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                fontWeight: isSelected
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                                fontSize: 14,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),

          // Quick actions
          Padding(
            padding: const EdgeInsets.all(24),
            child: PremiumButton.primary(
              icon: _navIndex == 3
                  ? Icons.account_balance_rounded
                  : Icons.add_rounded,
              label: _navIndex == 3 ? 'New Account' : 'New Goal',
              onPressed: _onFabPressed,
              fullWidth: true,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNavigationIcon(
    _NavItem item, {
    required bool isSelected,
    required Color color,
    required double size,
  }) {
    if (item.usesSaathiMark) {
      return SaathiMark(size: size, color: color);
    }
    return Icon(
      isSelected ? item.selectedIcon : item.icon,
      color: color,
      size: size,
    );
  }
}

/// Internal helper for nav item data.
class _NavItem {
  final String label;
  final IconData? icon;
  final IconData? selectedIcon;
  final bool usesSaathiMark;

  const _NavItem(
    this.label, {
    required this.icon,
    required this.selectedIcon,
  }) : usesSaathiMark = false;

  const _NavItem.saathi()
      : label = 'Sara',
        icon = null,
        selectedIcon = null,
        usesSaathiMark = true;
}
