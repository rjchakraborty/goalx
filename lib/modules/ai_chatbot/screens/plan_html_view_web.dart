// ignore_for_file: avoid_web_libraries_in_flutter, deprecated_member_use

import 'dart:html' as html;
import 'dart:ui_web' as ui_web;

import 'package:flutter/material.dart';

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
  late final String _viewType;

  @override
  void initState() {
    super.initState();
    _viewType = 'goalx-plan-${identityHashCode(this)}';

    try {
      ui_web.platformViewRegistry.registerViewFactory(_viewType, (_) {
        final iframe = html.IFrameElement()
          ..title = 'Sara financial plan'
          ..srcdoc = widget.htmlContent
          ..setAttribute('sandbox', '')
          ..style.width = '100%'
          ..style.height = '100%'
          ..style.border = '0';

        iframe.onLoad.first.then((_) => widget.onLoaded());
        iframe.onError.first.then(
          (_) => widget.onError('The browser could not render the plan.'),
        );
        return iframe;
      });
    } catch (error) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        widget.onError(error.toString());
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return HtmlElementView(viewType: _viewType);
  }
}
