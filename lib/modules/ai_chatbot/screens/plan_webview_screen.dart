import 'package:flutter/material.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'plan_html_view.dart';
import 'package:goal_x/utils/responsive_utils.dart';

class PlanWebViewScreen extends StatefulWidget {
  const PlanWebViewScreen({
    super.key,
    required this.htmlContent,
    this.title = 'Financial Plan',
  });

  final String htmlContent;
  final String title;

  @override
  State<PlanWebViewScreen> createState() => _PlanWebViewScreenState();
}

class _PlanWebViewScreenState extends State<PlanWebViewScreen> {
  bool _isLoading = true;
  bool _hasError = false;
  String? _errorMessage;
  int _renderGeneration = 0;

  static const int _loadTimeoutSeconds = 15;

  @override
  void initState() {
    super.initState();
    _startLoadTimeout(_renderGeneration);
  }

  void _retryLoad() {
    setState(() {
      _hasError = false;
      _errorMessage = null;
      _isLoading = true;
      _renderGeneration += 1;
    });
    _startLoadTimeout(_renderGeneration);
  }

  void _startLoadTimeout(int generation) {
    Future.delayed(const Duration(seconds: _loadTimeoutSeconds), () {
      if (!mounted || !_isLoading || generation != _renderGeneration) return;
      setState(() {
        _hasError = true;
        _errorMessage = 'Plan took too long to load. Please try again.';
        _isLoading = false;
      });
    });
  }

  void _handleLoaded() {
    if (!mounted) return;
    setState(() {
      _isLoading = false;
      _hasError = false;
      _errorMessage = null;
    });
  }

  void _handleError(String message) {
    CommonUtils.printLog('Plan view error: $message');
    if (!mounted) return;
    setState(() {
      _isLoading = false;
      _hasError = true;
      _errorMessage = 'Failed to load plan: $message';
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          if (!_hasError && !_isLoading)
            IconButton(
              icon: const Icon(Icons.refresh_rounded),
              onPressed: _retryLoad,
              tooltip: 'Refresh plan',
            ),
        ],
      ),
      body: Stack(
        children: [
          if (!_hasError)
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: ResponsiveUtils.maxDetailContentWidth,
                ),
                child: PlanHtmlView(
                  key: ValueKey<int>(_renderGeneration),
                  htmlContent: widget.htmlContent,
                  onLoaded: _handleLoaded,
                  onError: _handleError,
                ),
              ),
            )
          else
            _buildErrorView(context),
          if (_isLoading && !_hasError)
            const Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 16),
                  Text('Loading your plan...'),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildErrorView(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.error_outline_rounded,
              size: 64,
              color: Theme.of(context).colorScheme.error,
            ),
            const SizedBox(height: 16),
            Text(
              'Unable to Display Plan',
              style: Theme.of(context).textTheme.headlineSmall,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              _errorMessage ?? 'An unexpected error occurred',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).textTheme.bodySmall?.color,
                  ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                OutlinedButton.icon(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.arrow_back_rounded),
                  label: const Text('Go Back'),
                ),
                const SizedBox(width: 12),
                FilledButton.icon(
                  onPressed: _retryLoad,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Retry'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
