import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

class PlanHtmlView extends StatefulWidget {
  const PlanHtmlView({
    super.key,
    required this.htmlContent,
    required this.onLoaded,
    required this.onError,
  });

  final String htmlContent;
  final VoidCallback onLoaded;
  final ValueChanged<String> onError;

  @override
  State<PlanHtmlView> createState() => _PlanHtmlViewState();
}

class _PlanHtmlViewState extends State<PlanHtmlView> {
  WebViewController? _controller;
  bool _initialDocumentPending = true;

  @override
  void initState() {
    super.initState();
    try {
      _controller = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.disabled)
        ..setBackgroundColor(const Color(0x00000000))
        ..setNavigationDelegate(
          NavigationDelegate(
            onNavigationRequest: (request) {
              final url = request.url.toLowerCase();
              final isInlineDocument =
                  url == 'about:blank' || url.startsWith('data:text/html');
              if (_initialDocumentPending &&
                  request.isMainFrame &&
                  isInlineDocument) {
                _initialDocumentPending = false;
                return NavigationDecision.navigate;
              }
              return NavigationDecision.prevent;
            },
            onPageFinished: (_) {
              _initialDocumentPending = false;
              widget.onLoaded();
            },
            onWebResourceError: (error) => widget.onError(error.description),
          ),
        )
        ..loadHtmlString(widget.htmlContent);
    } catch (error) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        widget.onError(error.toString());
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null) return const SizedBox.shrink();
    return WebViewWidget(controller: controller);
  }
}
