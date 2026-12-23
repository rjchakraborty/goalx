import 'package:flutter/material.dart';

import 'app_message_host.dart';

/// Owns the transient draft-recovery notice for a single form route.
///
/// The app-level message host prevents route leakage and Scaffold/FAB layout
/// changes. The active-owner guard also prevents overlapping create routes
/// from presenting the same recovery message.
class DraftRestoredNoticeController {
  static DraftRestoredNoticeController? _activeOwner;

  int? _messageId;
  bool _disposed = false;

  bool get isShowing => _messageId != null;

  bool show({required VoidCallback onClear}) {
    if (_disposed || _messageId != null || _activeOwner != null) return false;

    _activeOwner = this;
    final shown = AppMessageController.instance.show(
      'Draft restored',
      'Your unfinished form is ready to continue.',
      type: AppMessageType.info,
      actionLabel: 'Clear',
      onAction: onClear,
      onDismissed: () {
        _messageId = null;
        if (identical(_activeOwner, this)) _activeOwner = null;
      },
    );
    if (!shown) {
      if (identical(_activeOwner, this)) _activeOwner = null;
      return false;
    }
    _messageId = AppMessageController.instance.current.value?.id;
    return _messageId != null;
  }

  void dismiss() {
    final messageId = _messageId;
    _messageId = null;
    if (identical(_activeOwner, this)) _activeOwner = null;
    if (messageId != null) AppMessageController.instance.dismiss(messageId);
  }

  void dispose() {
    _disposed = true;
    dismiss();
  }
}
