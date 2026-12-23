import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:goal_x/utils/common_utils.dart';

import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/modules/backup_restore/backup_restore_manager.dart';
import 'package:goal_x/utils/startup_destination.dart';

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key, this.destination = '/home'});
  final String destination;

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _fadeAnimation;
  late Animation<double> _scaleAnimation;

  String? _errorMessage;
  bool _canRetry = false;
  bool _isInitializing = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    );

    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.0, 0.6, curve: Curves.easeOut),
      ),
    );

    _scaleAnimation = Tween<double>(begin: 0.8, end: 1.0).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.0, 0.6, curve: Curves.easeOutBack),
      ),
    );

    _controller.forward();
    _initialize();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _initialize() async {
    if (_isInitializing) return;

    _isInitializing = true;
    setState(() {
      _errorMessage = null;
      _canRetry = false;
    });

    try {
      // Initialization tasks
      final initTasks = Future.wait([
        CommonUtils.createStore(),
        Future.sync(() => BackupRestoreManager.instance),
      ]);

      await initTasks;

      // Initialize Firebase
      await FirebaseController.to.initialize();

      if (!mounted) return;

      // Navigate
      final isLoggedIn = FirebaseController.to.isLoggedIn;
      if (isLoggedIn) {
        Get.offAllNamed(startupDestination(widget.destination));
      } else {
        Get.offAllNamed('/auth', arguments: startupDestination(widget.destination));
      }
    } catch (e) {
      debugPrint('Initialization error: $e');
      if (!mounted) return;

      // Determine error type and provide helpful message
      String errorMessage;
      bool canRetry = true;

      final errorString = e.toString().toLowerCase();
      if (errorString.contains('network') ||
          errorString.contains('socket') ||
          errorString.contains('connection')) {
        errorMessage =
            'Unable to connect. Please check your internet connection and try again.';
      } else if (errorString.contains('firebase') ||
          errorString.contains('configuration')) {
        errorMessage = 'App configuration error. Please restart the app.';
        canRetry = true;
      } else if (errorString.contains('timeout')) {
        errorMessage =
            'Connection timed out. Please check your internet and try again.';
      } else {
        errorMessage = 'Something went wrong. Please try again.';
      }

      setState(() {
        _errorMessage = errorMessage;
        _canRetry = canRetry;
        _isInitializing = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Center(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, child) {
            return FadeTransition(
              opacity: _fadeAnimation,
              child: Transform.scale(
                scale: _scaleAnimation.value,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    // Logo Text
                    Text(
                      'GoalX',
                      style: TextStyle(
                        fontFamily: 'Montserrat',
                        fontSize: 48,
                        fontWeight: FontWeight.bold,
                        color: Theme.of(context).colorScheme.primary,
                        letterSpacing: -1.5,
                      ),
                    ),
                    const SizedBox(height: 16),
                    // Error state or loading indicator
                    if (_errorMessage != null) ...[
                      const SizedBox(height: 24),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 32),
                        child: Text(
                          _errorMessage!,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 14,
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      if (_canRetry)
                        ElevatedButton.icon(
                          onPressed: _isInitializing ? null : _initialize,
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Retry'),
                          style: ElevatedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 24, vertical: 12),
                          ),
                        ),
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: () => Get.offAllNamed('/auth',
                            arguments: startupDestination(widget.destination)),
                        child: const Text('Continue without account'),
                      ),
                    ] else
                      SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            Theme.of(context)
                                .colorScheme
                                .primary
                                .withOpacity(0.5),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
