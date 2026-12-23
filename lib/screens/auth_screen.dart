import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:get/get.dart';
import '../firebase/firebase_controller.dart';
import '../theme/text_style_manager.dart';
import '../widgets/premium/premium_button.dart';
import '../widgets/auth/email_password_form.dart';
import '../widgets/app_message_host.dart';
import '../theme/design_tokens.dart';
import '../theme/interaction_state_colors.dart';
import '../utils/responsive_utils.dart';
import '../services/flow_diagnostics.dart';
import '../utils/startup_destination.dart';

/// Authentication screen for GoalX.
/// Allows users to continue as guest (anonymous auth) or sign in/sign up.
class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key, this.destination = '/home'});
  final String destination;

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _fadeIn;
  bool _isEmailSheetOpen = false;
  Worker? _settledAuthWorker;
  bool _homeCheckScheduled = false;
  bool _homeNavigationStarted = false;
  late final FlowDiagnostics _screenFlow;

  @override
  void initState() {
    super.initState();
    _screenFlow = FlowDiagnostics('auth.screen');
    if (Get.isRegistered<FirebaseController>()) {
      final auth = FirebaseController.to;
      _settledAuthWorker = everAll(
        [auth.firebaseUser, auth.isAuthOperationInProgress, auth.isInitialized],
        (_) => _scheduleSettledNavigation(),
      );
      _scheduleSettledNavigation();
    }
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
    );
    _fadeIn = Tween<double>(begin: 0, end: 1).animate(_controller);
    _controller.forward();
  }

  @override
  void dispose() {
    _settledAuthWorker?.dispose();
    _screenFlow.event('disposed');
    _controller.dispose();
    super.dispose();
  }

  void _scheduleSettledNavigation() {
    if (!mounted ||
        _homeCheckScheduled ||
        _homeNavigationStarted ||
        _isEmailSheetOpen ||
        !FirebaseController.to.hasSettledSignedInUser) {
      return;
    }
    _homeCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _homeCheckScheduled = false;
      if (mounted &&
          !_isEmailSheetOpen &&
          FirebaseController.to.hasSettledSignedInUser) {
        _screenFlow.event('settled_session_detected');
        _navigateHome();
      }
    });
  }

  void _navigateHome() {
    if (!mounted || _homeNavigationStarted) return;
    _homeNavigationStarted = true;
    _screenFlow.event('home_navigation_requested');
    Get.offAllNamed(startupDestination(widget.destination));
  }

  /// Handles anonymous sign-in and navigation
  Future<void> _handleGuestSignIn() async {
    try {
      await FirebaseController.to.signInAnonymously();
      if (!mounted) return;
      // Navigate to HomeScreen (replace all)
      _navigateHome();
    } catch (e) {
      debugPrint('Auth screen error: $e');
      _showErrorMessage('Sign In Failed', e.toString());
    }
  }

  /// Handles Google sign-in
  Future<void> _handleGoogleSignIn() async {
    try {
      final result = await FirebaseController.to.signInWithGoogle();
      _screenFlow.event(result == null
          ? 'google_returned_without_credential'
          : 'google_credential_received');
      if (mounted && result != null) {
        // Navigate to HomeScreen (replace all)
        _navigateHome();
      }
    } catch (e) {
      debugPrint('Google sign-in error: $e');
      _showErrorMessage('Google Sign In Failed', e.toString());
    }
  }

  /// Handles Apple sign-in
  Future<void> _handleAppleSignIn() async {
    try {
      final result = await FirebaseController.to.signInWithApple();
      if (mounted && result != null) {
        // Navigate to HomeScreen (replace all)
        _navigateHome();
      }
    } catch (e) {
      debugPrint('Apple sign-in error: $e');
      _showErrorMessage('Apple Sign In Failed', e.toString());
    }
  }

  /// Shows the email/password authentication bottom sheet
  Future<void> _showEmailAuthBottomSheet() async {
    if (_isEmailSheetOpen ||
        FirebaseController.to.isAuthOperationInProgress.value) {
      return;
    }

    setState(() => _isEmailSheetOpen = true);
    final theme = Theme.of(context);

    bool? didAuthenticate;
    ModalRoute<bool>? emailSheetRoute;
    try {
      didAuthenticate = await Get.bottomSheet<bool>(
        Builder(
          builder: (sheetContext) {
            emailSheetRoute ??= ModalRoute.of<bool>(sheetContext);
            return Padding(
              // Reserve the system area outside the sheet when the keyboard
              // makes its scrollable content occupy the available height.
              padding: EdgeInsets.only(
                top: MediaQuery.viewPaddingOf(sheetContext).top,
              ),
              child: Container(
                key: const Key('auth-email-sheet'),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surface,
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(24)),
                ),
                child: SafeArea(
                  top: false,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        SizedBox(
                          height: DesignTokens.minTouchTarget,
                          width: double.infinity,
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              Container(
                                width: 40,
                                height: 4,
                                decoration: BoxDecoration(
                                  color: theme.colorScheme.onSurface
                                      .withOpacity(0.25),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                              ),
                              Align(
                                alignment: Alignment.centerRight,
                                child: Obx(
                                  () => IconButton(
                                    key: const Key('auth-email-close'),
                                    tooltip: 'Close email sign in',
                                    onPressed: FirebaseController
                                            .to.isAuthOperationInProgress.value
                                        ? null
                                        : () {
                                            FocusManager.instance.primaryFocus
                                                ?.unfocus();
                                            Navigator.of(sheetContext)
                                                .pop(false);
                                          },
                                    icon: const Icon(Icons.close_rounded),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 8),

                        // Title
                        Text(
                          'Continue with email',
                          style: TextStyleManager.headerStyle(context).copyWith(
                            fontSize: 22,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Sign in or create an account to sync your progress',
                          style: TextStyleManager.bodyStyle(context).copyWith(
                            color: theme.colorScheme.onSurface.withOpacity(0.7),
                          ),
                        ),
                        const SizedBox(height: 24),

                        // Email/Password Form
                        Obx(
                          () => AbsorbPointer(
                            absorbing: FirebaseController
                                .to.isAuthOperationInProgress.value,
                            child: EmailPasswordForm(
                              onSuccess: () {
                                FocusManager.instance.primaryFocus?.unfocus();
                                // Pop this modal route directly; feedback is owned by
                                // the root message host and does not own navigation.
                                Navigator.of(sheetContext).pop(true);
                              },
                            ),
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
        isScrollControlled: true,
        ignoreSafeArea: false,
        backgroundColor: Colors.transparent,
      );
      final route = emailSheetRoute;
      if (route != null) {
        await route.completed;
      }
    } finally {
      if (mounted) {
        setState(() => _isEmailSheetOpen = false);
      }
    }

    if (!mounted || didAuthenticate != true) {
      return;
    }

    // The sheet route has completed its reverse transition and removed its
    // overlay entries, so replacing the authentication stack cannot reveal the
    // authenticated route beneath a still-visible form.
    _navigateHome();
  }

  /// Show an error through the central app message host.
  void _showErrorMessage(String title, String message) {
    if (!mounted) return;
    // Clean up the error message for user display
    String cleanMessage = message;
    if (cleanMessage.startsWith('Exception: ')) {
      cleanMessage = cleanMessage.substring(11);
    }

    CommonUtils.showCommonToast(
      title,
      cleanMessage,
      duration: const Duration(seconds: 5),
    );
  }

  /// Build Google Sign In button
  Widget _buildGoogleSignInButton() {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final colorScheme = theme.colorScheme;
    final actionBorder = BorderSide(
      color: InteractionStateColors.of(context).unselectedBorder,
      width: DesignTokens.borderWidthThin,
    );

    return Obx(() => PremiumButton(
          label: 'Continue with Google',
          icon: Icons.g_mobiledata_rounded,
          onPressed: FirebaseController.to.isAuthOperationInProgress.value
              ? null
              : _handleGoogleSignIn,
          isLoading: FirebaseController.to.isGoogleSignInLoading.value,
          // Ensure button is always White with Black text
          backgroundColor: isDark ? colorScheme.primary : colorScheme.surface,
          foregroundColor:
              isDark ? colorScheme.onPrimary : colorScheme.onSurface,
          side: actionBorder,
          minimumSize: const Size.fromHeight(48),
          fullWidth: true,
        ));
  }

  /// Build Apple Sign In button on supported native platforms and web.
  Widget _buildAppleSignInButton() {
    if (!FirebaseController.supportsAppleSignIn) {
      return const SizedBox.shrink();
    }

    final actionBorder = BorderSide(
      color: InteractionStateColors.of(context).unselectedBorder,
      width: DesignTokens.borderWidthThin,
    );

    return Obx(() => PremiumButton(
          label: 'Continue with Apple',
          icon: Icons.apple_rounded,
          onPressed: FirebaseController.to.isAuthOperationInProgress.value
              ? null
              : _handleAppleSignIn,
          isLoading: FirebaseController.to.isAppleSignInLoading.value,
          backgroundColor: Colors.black, // Standard Apple Black
          foregroundColor: Colors.white,
          disabledBackgroundColor: Colors.black,
          disabledForegroundColor: Colors.white.withValues(alpha: 0.72),
          side: actionBorder,
          minimumSize: const Size.fromHeight(48),
          fullWidth: true,
        ));
  }

  Widget _buildBrandGroup(
    BuildContext context, {
    required bool compact,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final markSize = compact ? 56.0 : 72.0;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          container: true,
          image: true,
          label: 'GoalX logo',
          child: ExcludeSemantics(
            child: Material(
              key: const Key('auth-brand-mark'),
              color: colorScheme.surface,
              elevation: DesignTokens.elevationLow,
              shadowColor: Theme.of(context).shadowColor,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(DesignTokens.featureRadius),
                side: BorderSide(color: colorScheme.outlineVariant),
              ),
              child: SizedBox.square(
                dimension: markSize,
                child: Padding(
                  padding: EdgeInsets.all(compact ? 12 : 14),
                  child: Image.asset(
                    kIsWeb
                        ? 'assets/images/app_logo.webp'
                        : 'assets/images/app_logo.png',
                    color: colorScheme.onSurface,
                    colorBlendMode: BlendMode.srcIn,
                    filterQuality: FilterQuality.high,
                    errorBuilder: (context, error, stackTrace) => Icon(
                      Icons.flag_rounded,
                      size: compact ? 28 : 36,
                      color: colorScheme.onSurface,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        SizedBox(
            height: compact ? DesignTokens.spacingM : DesignTokens.spacingL),
        Text(
          'GoalX',
          style: TextStyleManager.headerStyle(context).copyWith(
            fontSize: compact ? 28 : 32,
            fontWeight: FontWeight.w600,
            color: colorScheme.onSurface,
          ),
        ),
        const SizedBox(height: DesignTokens.spacingS),
        Text(
          'Set goals and achieve them.',
          textAlign: TextAlign.center,
          style: TextStyleManager.bodyStyle(context).copyWith(
            fontSize: 16,
            fontWeight: FontWeight.w400,
            color: colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _buildAuthActionsCard(
    BuildContext context, {
    required bool compact,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final actionBorder = BorderSide(
      color: InteractionStateColors.of(context).unselectedBorder,
      width: DesignTokens.borderWidthThin,
    );
    final spacing = compact ? DesignTokens.spacingM : DesignTokens.spacingL;

    return Semantics(
      container: true,
      label: 'Sign in options',
      child: Card(
        key: const Key('auth-actions-card'),
        child: Padding(
          padding: EdgeInsets.all(
            compact
                ? DesignTokens.cardPaddingMedium
                : DesignTokens.cardPaddingLarge,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildGoogleSignInButton(),
              SizedBox(height: spacing),
              _buildAppleSignInButton(),
              if (FirebaseController.supportsAppleSignIn)
                SizedBox(height: spacing),
              Obx(() => PremiumButton.outlined(
                    label: 'Continue with Email',
                    icon: Icons.email_outlined,
                    onPressed:
                        FirebaseController.to.isAuthOperationInProgress.value ||
                                _isEmailSheetOpen
                            ? null
                            : _showEmailAuthBottomSheet,
                    minimumSize: const Size.fromHeight(48),
                    fullWidth: true,
                    side: actionBorder,
                  )),
              SizedBox(height: spacing),
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal:
                      compact ? DesignTokens.spacingS : DesignTokens.spacingL,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Divider(
                        color: colorScheme.onSurfaceVariant.withValues(
                          alpha: 0.3,
                        ),
                        thickness: 1,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: DesignTokens.spacingL,
                      ),
                      child: Text(
                        'OR',
                        style: TextStyleManager.bodyStyle(context).copyWith(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Divider(
                        color: colorScheme.onSurfaceVariant.withValues(
                          alpha: 0.3,
                        ),
                        thickness: 1,
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(height: spacing),
              Obx(() => PremiumButton.outlined(
                    label: 'Continue as Guest',
                    onPressed:
                        FirebaseController.to.isAuthOperationInProgress.value
                            ? null
                            : _handleGuestSignIn,
                    isLoading:
                        FirebaseController.to.isAnonymousSignInLoading.value,
                    minimumSize: const Size.fromHeight(48),
                    fullWidth: true,
                    side: actionBorder,
                  )),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textSecondary = theme.colorScheme.onSurfaceVariant;
    final background = theme.scaffoldBackgroundColor;

    return Scaffold(
      backgroundColor: background,
      body: DecoratedBox(
        key: const Key('auth-welcome-atmosphere'),
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(0, -0.65),
            radius: 0.95,
            colors: [
              theme.colorScheme.tertiary.withValues(
                alpha: theme.brightness == Brightness.dark ? 0.12 : 0.14,
              ),
              theme.colorScheme.tertiary.withValues(alpha: 0.045),
              theme.colorScheme.tertiary.withValues(alpha: 0),
            ],
            stops: const [0, 0.55, 1],
          ),
        ),
        child: SafeArea(
          child: ValueListenableBuilder<AppMessageData?>(
            valueListenable: AppMessageController.instance.current,
            builder: (context, appMessage, _) => FadeTransition(
              opacity: _fadeIn,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final mediaQuery = MediaQuery.of(context);
                  final textScale = mediaQuery.textScaler.scale(1);
                  final compact = constraints.maxHeight < 680 ||
                      mediaQuery.viewInsets.bottom > 0 ||
                      textScale > 1.15;
                  final verticalPadding =
                      compact ? DesignTokens.spacingL : DesignTokens.spacingXxl;
                  final horizontalPadding =
                      ResponsiveUtils.getResponsivePadding(
                    context,
                    mobile: const EdgeInsets.symmetric(horizontal: 24),
                    tablet: const EdgeInsets.symmetric(horizontal: 48),
                    desktop: const EdgeInsets.symmetric(horizontal: 64),
                  );
                  final minContentHeight =
                      (constraints.maxHeight - (verticalPadding * 2))
                          .clamp(0.0, double.infinity)
                          .toDouble();
                  final feedbackClearance =
                      appMessage == null ? 0.0 : DesignTokens.minTouchTarget;

                  return AnimatedPadding(
                    key: const Key('auth-feedback-clearance'),
                    padding: EdgeInsets.only(top: feedbackClearance),
                    duration: DesignTokens.durationMedium,
                    curve: DesignTokens.curveEnter,
                    child: SingleChildScrollView(
                      key: const Key('auth-content'),
                      padding: EdgeInsets.fromLTRB(
                        horizontalPadding.left,
                        verticalPadding,
                        horizontalPadding.right,
                        verticalPadding,
                      ),
                      child: ConstrainedBox(
                        constraints:
                            BoxConstraints(minHeight: minContentHeight),
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 480),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _buildBrandGroup(context, compact: compact),
                                SizedBox(
                                  height: compact
                                      ? DesignTokens.spacingXl
                                      : DesignTokens.spacingXxl,
                                ),
                                _buildAuthActionsCard(context,
                                    compact: compact),
                                SizedBox(
                                  height: compact
                                      ? DesignTokens.spacingL
                                      : DesignTokens.spacingXl,
                                ),
                                Padding(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: compact
                                        ? DesignTokens.spacingS
                                        : DesignTokens.spacingXl,
                                  ),
                                  child: Text(
                                    'By continuing, you agree to our Terms of Service and Privacy Policy',
                                    textAlign: TextAlign.center,
                                    style: TextStyleManager.bodyStyle(context)
                                        .copyWith(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w400,
                                      color: textSecondary,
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
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
