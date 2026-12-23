import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';
import 'package:goal_x/theme/text_style_manager.dart';
import 'package:goal_x/widgets/premium/premium_button.dart';

/// Mode for the email/password form
enum EmailAuthMode {
  signIn,
  signUp,
}

/// A reusable email/password authentication form widget.
///
/// Supports both sign-in and sign-up modes with proper validation
/// and error handling.
class EmailPasswordForm extends StatefulWidget {
  const EmailPasswordForm({
    super.key,
    this.initialMode = EmailAuthMode.signIn,
    this.onSuccess,
    this.showModeToggle = true,
    this.compact = false,
  });

  /// Initial mode (sign in or sign up)
  final EmailAuthMode initialMode;

  /// Callback when authentication is successful
  final VoidCallback? onSuccess;

  /// Whether to show the toggle between sign-in and sign-up modes
  final bool showModeToggle;

  /// Use compact styling (less padding)
  final bool compact;

  @override
  State<EmailPasswordForm> createState() => _EmailPasswordFormState();
}

class _EmailPasswordFormState extends State<EmailPasswordForm> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  final _confirmPasswordFocusNode = FocusNode();
  final _displayNameController = TextEditingController();

  late EmailAuthMode _mode;
  bool _obscurePassword = true;
  bool _obscureConfirmPassword = true;
  String? _errorMessage;
  String? _statusMessage;
  bool _isSubmitting = false;
  bool _isSendingReset = false;

  bool get _isBusy =>
      _isSubmitting ||
      _isSendingReset ||
      FirebaseController.to.isAuthOperationInProgress.value;

  @override
  void initState() {
    super.initState();
    _mode = widget.initialMode;
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    _confirmPasswordFocusNode.dispose();
    _displayNameController.dispose();
    super.dispose();
  }

  bool get _isSignUp => _mode == EmailAuthMode.signUp;

  String? _validateEmail(String? value) {
    if (value == null || value.trim().isEmpty) {
      return 'Email is required';
    }
    // Basic email validation
    final emailRegex = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');
    if (!emailRegex.hasMatch(value.trim())) {
      return 'Please enter a valid email address';
    }
    return null;
  }

  String? _validatePassword(String? value) {
    if (value == null || value.isEmpty) {
      return 'Password is required';
    }

    // Only enforce full policy for sign-up, not sign-in
    if (_isSignUp) {
      if (value.length < 8) {
        return 'Password must be at least 8 characters';
      }
      if (!RegExp(r'[A-Z]').hasMatch(value)) {
        return 'Password must contain an uppercase letter';
      }
      if (!RegExp(r'[a-z]').hasMatch(value)) {
        return 'Password must contain a lowercase letter';
      }
      if (!RegExp(r'[0-9]').hasMatch(value)) {
        return 'Password must contain a number';
      }
    }

    return null;
  }

  String? _validateConfirmPassword(String? value) {
    if (_isSignUp) {
      if (value == null || value.isEmpty) {
        return 'Please confirm your password';
      }
      if (value != _passwordController.text) {
        return 'Passwords do not match';
      }
    }
    return null;
  }

  Future<void> _submit() async {
    if (_isBusy) return;
    setState(() {
      _errorMessage = null;
      _statusMessage = null;
    });

    if (!_formKey.currentState!.validate()) {
      return;
    }

    final email = _emailController.text.trim();
    final password = _passwordController.text;
    setState(() => _isSubmitting = true);

    try {
      if (_isSignUp) {
        final displayName = _displayNameController.text.trim();
        await FirebaseController.to.createUserWithEmailAndPassword(
          email: email,
          password: password,
          displayName: displayName.isNotEmpty ? displayName : null,
        );
      } else {
        await FirebaseController.to.signInWithEmailAndPassword(
          email: email,
          password: password,
        );
      }

      if (!mounted) return;
      TextInput.finishAutofillContext();
      widget.onSuccess?.call();
    } catch (e) {
      if (!mounted) return;
      String message = e.toString();
      if (message.startsWith('Exception: ')) {
        message = message.substring(11);
      }
      setState(() => _errorMessage = message);
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  Future<void> _handleForgotPassword() async {
    if (_isBusy) return;
    final email = _emailController.text.trim();

    if (email.isEmpty) {
      setState(() => _errorMessage = 'Please enter your email address first');
      return;
    }

    final emailError = _validateEmail(email);
    if (emailError != null) {
      setState(() => _errorMessage = emailError);
      return;
    }

    setState(() {
      _isSendingReset = true;
      _errorMessage = null;
      _statusMessage = null;
    });
    try {
      await FirebaseController.to.sendPasswordResetEmail(email);

      if (!mounted) return;

      setState(() => _statusMessage =
          'If an account uses this email, you’ll receive password reset instructions. Check your inbox and spam folder.');
    } catch (e) {
      if (!mounted) return;
      String message = e.toString();
      if (message.startsWith('Exception: ')) {
        message = message.substring(11);
      }
      setState(() => _errorMessage = message);
    } finally {
      if (mounted) setState(() => _isSendingReset = false);
    }
  }

  void _toggleMode() {
    if (_isBusy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _mode = _isSignUp ? EmailAuthMode.signIn : EmailAuthMode.signUp;
      _errorMessage = null;
      _statusMessage = null;
      _obscurePassword = true;
      _obscureConfirmPassword = true;
      _passwordController.clear();
      _confirmPasswordController.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final interactionColors = InteractionStateColors.of(context);
    final padding = widget.compact ? 8.0 : 12.0;
    final enabledInputBorder = OutlineInputBorder(
      borderRadius: DesignTokens.inputBorderRadius,
      borderSide: BorderSide(
        color: interactionColors.unselectedBorder,
        width: DesignTokens.borderWidthThin,
      ),
    );

    return Obx(() {
      final operationInProgress =
          FirebaseController.to.isAuthOperationInProgress.value;
      final busy = _isSubmitting || _isSendingReset || operationInProgress;
      return AutofillGroup(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Display name field (sign up only)
              if (_isSignUp) ...[
                TextFormField(
                  controller: _displayNameController,
                  enabled: !busy,
                  autofillHints: const [AutofillHints.name],
                  decoration: InputDecoration(
                    labelText: 'Display Name (optional)',
                    hintText: 'How should we call you?',
                    prefixIcon: const Icon(Icons.person_outline_rounded),
                    border: enabledInputBorder,
                    enabledBorder: enabledInputBorder,
                  ),
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.next,
                ),
                SizedBox(height: padding),
              ],

              // Email field
              Semantics(
                identifier: 'auth-email-input',
                child: TextFormField(
                  controller: _emailController,
                  enabled: !busy,
                  autofillHints: const [
                    AutofillHints.username,
                    AutofillHints.email
                  ],
                  decoration: InputDecoration(
                    labelText: 'Email',
                    hintText: 'your@email.com',
                    prefixIcon: const Icon(Icons.email_outlined),
                    border: enabledInputBorder,
                    enabledBorder: enabledInputBorder,
                  ),
                  keyboardType: TextInputType.emailAddress,
                  autocorrect: false,
                  enableSuggestions: false,
                  textCapitalization: TextCapitalization.none,
                  textInputAction: TextInputAction.next,
                  validator: _validateEmail,
                ),
              ),
              SizedBox(height: padding),

              // Password field
              Semantics(
                identifier: 'auth-password-input',
                child: TextFormField(
                  controller: _passwordController,
                  enabled: !busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  autofillHints: [
                    _isSignUp
                        ? AutofillHints.newPassword
                        : AutofillHints.password,
                  ],
                  decoration: InputDecoration(
                    labelText: 'Password',
                    hintText: _isSignUp
                        ? 'At least 8 characters'
                        : 'Enter your password',
                    helperText: _isSignUp
                        ? '8+ characters with uppercase, lowercase and a number'
                        : null,
                    helperMaxLines: 2,
                    prefixIcon: const Icon(Icons.lock_outline_rounded),
                    suffixIcon: IconButton(
                      tooltip:
                          _obscurePassword ? 'Show password' : 'Hide password',
                      icon: Icon(_obscurePassword
                          ? Icons.visibility_off_rounded
                          : Icons.visibility_rounded),
                      onPressed: busy
                          ? null
                          : () => setState(
                              () => _obscurePassword = !_obscurePassword),
                    ),
                    border: enabledInputBorder,
                    enabledBorder: enabledInputBorder,
                  ),
                  obscureText: _obscurePassword,
                  textInputAction:
                      _isSignUp ? TextInputAction.next : TextInputAction.done,
                  validator: _validatePassword,
                  onFieldSubmitted: _isSignUp
                      ? (_) => _confirmPasswordFocusNode.requestFocus()
                      : (_) => _submit(),
                ),
              ),
              SizedBox(height: padding),

              // Confirm password field (sign up only)
              if (_isSignUp) ...[
                TextFormField(
                  controller: _confirmPasswordController,
                  focusNode: _confirmPasswordFocusNode,
                  enabled: !busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  autofillHints: const [AutofillHints.newPassword],
                  decoration: InputDecoration(
                    labelText: 'Confirm Password',
                    hintText: 'Re-enter your password',
                    prefixIcon: const Icon(Icons.lock_outline_rounded),
                    suffixIcon: IconButton(
                      tooltip: _obscureConfirmPassword
                          ? 'Show confirm password'
                          : 'Hide confirm password',
                      icon: Icon(_obscureConfirmPassword
                          ? Icons.visibility_off_rounded
                          : Icons.visibility_rounded),
                      onPressed: busy
                          ? null
                          : () => setState(() => _obscureConfirmPassword =
                              !_obscureConfirmPassword),
                    ),
                    border: enabledInputBorder,
                    enabledBorder: enabledInputBorder,
                  ),
                  obscureText: _obscureConfirmPassword,
                  textInputAction: TextInputAction.done,
                  validator: _validateConfirmPassword,
                  onFieldSubmitted: (_) => _submit(),
                ),
                SizedBox(height: padding),
              ],

              if (_statusMessage != null) ...[
                Semantics(
                  liveRegion: true,
                  child: Text(
                    _statusMessage!,
                    key: const Key('auth-email-status'),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                ),
                SizedBox(height: padding),
              ],

              // Error message
              if (_errorMessage != null) ...[
                Container(
                  key: const Key('auth-email-error'),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color:
                        theme.colorScheme.errorContainer.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(DesignTokens.radius),
                    border: Border.all(
                      color: theme.colorScheme.error,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.error_outline_rounded,
                        size: 18,
                        color: interactionColors.informationErrorForeground,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _errorMessage!,
                          style: TextStyleManager.bodyStyle(context).copyWith(
                            color: interactionColors.informationErrorForeground,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: padding),
              ],

              // Forgot password link (sign in only)
              if (!_isSignUp) ...[
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: busy ? null : _handleForgotPassword,
                    child: Text(
                      _isSendingReset
                          ? 'Sending instructions…'
                          : 'Forgot password?',
                      style: TextStyleManager.bodyStyle(context).copyWith(
                        color: theme.colorScheme.primary,
                        fontWeight: FontWeight.w500,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ),
              ],

              const SizedBox(height: 8),

              // Submit button
              Semantics(
                identifier: 'auth-email-submit',
                child: PremiumButton(
                  label: _isSignUp ? 'Create Account' : 'Sign In',
                  icon: _isSignUp
                      ? Icons.person_add_rounded
                      : Icons.login_rounded,
                  onPressed: busy ? null : _submit,
                  isLoading: _isSubmitting,
                  fullWidth: true,
                ),
              ),

              // Mode toggle
              if (widget.showModeToggle) ...[
                const SizedBox(height: 16),
                Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      _isSignUp
                          ? 'Already have an account?'
                          : 'Don\'t have an account?',
                      style: TextStyleManager.bodyStyle(context).copyWith(
                        fontSize: 13,
                      ),
                    ),
                    TextButton(
                      onPressed: busy ? null : _toggleMode,
                      child: Text(
                        _isSignUp ? 'Sign In' : 'Sign Up',
                        style: TextStyleManager.bodyStyle(context).copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      );
    });
  }
}
