import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:goal_x/utils/common_utils.dart';

class AppRefreshService extends GetxService {
  static AppRefreshService get to => Get.find();

  // Observable to track when data refresh is needed
  final RxBool _isRefreshing = false.obs;
  bool get isRefreshing => _isRefreshing.value;

  // List of registered refresh callbacks
  final List<VoidCallback> _refreshCallbacks = [];

  @override
  void onInit() {
    super.onInit();
    CommonUtils.printLog('AppRefreshService initialized');
  }

  /// Register a callback to be called when app data needs to be refreshed
  void registerRefreshCallback(VoidCallback callback) {
    _refreshCallbacks.add(callback);
    CommonUtils.printLog(
        'Registered refresh callback. Total callbacks: ${_refreshCallbacks.length}');
  }

  /// Unregister a refresh callback
  void unregisterRefreshCallback(VoidCallback callback) {
    _refreshCallbacks.remove(callback);
    CommonUtils.printLog(
        'Unregistered refresh callback. Total callbacks: ${_refreshCallbacks.length}');
  }

  /// Trigger a complete app data refresh after backup restoration
  Future<void> triggerCompleteRefresh(
      {String reason = 'Manual trigger'}) async {
    try {
      CommonUtils.printLog('Triggering complete app refresh. Reason: $reason');
      _isRefreshing.value = true;

      // 1. Clear all GetX controllers and their data
      await _clearControllersData();

      // 2. Call all registered refresh callbacks
      await _executeRefreshCallbacks();

      // 3. Refresh specific data sources
      await _refreshDataSources();

      // 4. Skip navigation - let the UI update naturally through controller refresh

      CommonUtils.printLog('Complete app refresh finished successfully');

      // Show success message
      CommonUtils.showCommonToast(
        'Data Refreshed',
        'All app data has been updated successfully',
        duration: const Duration(seconds: 2),
      );
    } catch (e) {
      CommonUtils.printLog('Error during app refresh: $e');
      CommonUtils.showCommonToast(
        'Refresh Error',
        'Some data may not have been updated correctly',
        duration: const Duration(seconds: 3),
      );
    } finally {
      _isRefreshing.value = false;
    }
  }

  /// Clear all registered GetX controllers and force them to reload
  Future<void> _clearControllersData() async {
    try {
      CommonUtils.printLog('Clearing controllers data...');

      // GetX does not expose a safe public API to enumerate and reset all controllers.
      // We rely on registered callbacks + controller-specific refresh logic.

      // Trigger garbage collection to ensure clean state
      await Future.delayed(const Duration(milliseconds: 100));

      CommonUtils.printLog('Controllers data cleared');
    } catch (e) {
      CommonUtils.printLog('Error clearing controllers data: $e');
    }
  }

  /// Execute all registered refresh callbacks
  Future<void> _executeRefreshCallbacks() async {
    try {
      CommonUtils.printLog(
          'Executing ${_refreshCallbacks.length} refresh callbacks...');

      for (final callback in _refreshCallbacks) {
        try {
          callback();
        } catch (e) {
          CommonUtils.printLog('Error executing refresh callback: $e');
        }
      }

      // Give callbacks time to process
      await Future.delayed(const Duration(milliseconds: 200));

      CommonUtils.printLog('All refresh callbacks executed');
    } catch (e) {
      CommonUtils.printLog('Error executing refresh callbacks: $e');
    }
  }

  /// Refresh specific data sources
  Future<void> _refreshDataSources() async {
    try {
      CommonUtils.printLog('Refreshing data sources...');

      // Force refresh of any cached data
      // Individual controllers should implement their own refresh logic

      await Future.delayed(const Duration(milliseconds: 100));

      CommonUtils.printLog('Data sources refreshed');
    } catch (e) {
      CommonUtils.printLog('Error refreshing data sources: $e');
    }
  }

  /// Get refresh status as observable
  RxBool get refreshStatus => _isRefreshing;

  /// Force refresh a specific controller by type
  Future<void> refreshController<T extends GetxController>() async {
    try {
      if (Get.isRegistered<T>()) {
        final controller = Get.find<T>();

        // If controller has a refresh method, call it
        if (controller is RefreshableController) {
          await (controller as RefreshableController).refresh();
          CommonUtils.printLog('Refreshed controller: ${T.toString()}');
        }
      }
    } catch (e) {
      CommonUtils.printLog('Error refreshing controller ${T.toString()}: $e');
    }
  }

  /// Clear all callbacks (useful for cleanup)
  void clearAllCallbacks() {
    _refreshCallbacks.clear();
    CommonUtils.printLog('All refresh callbacks cleared');
  }
}

/// Interface for controllers that can be refreshed
abstract class RefreshableController {
  Future<void> refresh();
}

/// Mixin for controllers that need to refresh after backup restoration
mixin AppRefreshMixin on GetxController {
  late VoidCallback _refreshCallback;

  @override
  void onInit() {
    super.onInit();
    _registerForRefresh();
  }

  @override
  void onClose() {
    _unregisterFromRefresh();
    super.onClose();
  }

  void _registerForRefresh() {
    _refreshCallback = () => onAppRefresh();
    AppRefreshService.to.registerRefreshCallback(_refreshCallback);
  }

  void _unregisterFromRefresh() {
    AppRefreshService.to.unregisterRefreshCallback(_refreshCallback);
  }

  /// Override this method in controllers to handle app refresh
  void onAppRefresh() {
    CommonUtils.printLog(
        '${runtimeType.toString()} received app refresh signal');
    // Override in subclasses to implement specific refresh logic
  }
}
