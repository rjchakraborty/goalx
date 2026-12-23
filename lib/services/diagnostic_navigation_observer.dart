import 'package:flutter/widgets.dart';
import 'flow_diagnostics.dart';

/// Named screen breadcrumbs only; never route arguments or generated URLs.
class DiagnosticNavigationObserver extends NavigatorObserver {
  static const _screens = {
    '/': 'splash',
    '/auth': 'auth',
    '/home': 'home',
    '/ai-chatbot': 'saathi',
    '/billing': 'billing',
  };

  void _record(Route<dynamic>? route) {
    final screen = _screens[route?.settings.name];
    if (screen != null) FlowDiagnostics('navigation').event(screen);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _record(route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _record(previousRoute);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      _record(newRoute);
}
