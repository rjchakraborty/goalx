import 'package:get/get.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/storage/storage_manager.dart';
import 'package:goal_x/modules/backup_restore/backup_restore_manager.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/services/app_refresh_service.dart';
import 'package:goal_x/utils/common_utils.dart';

class HomeController extends GetxController with AppRefreshMixin {
  static HomeController get to => Get.find();

  final StorageManager _storageManager = StorageManager();
  final Rxn<Currency> selectedCurrency = Rxn<Currency>();
  BackupRestoreManager? _backupManager;
  final RxBool hasInitialized = false.obs;
  final RxList<AccountTransaction> transactions = <AccountTransaction>[].obs;
  final RxList<DateTime> allDates = <DateTime>[].obs;
  final RxMap<DateTime, double> dailyNet = <DateTime, double>{}.obs;

  @override
  void onInit() {
    super.onInit();
    _initializeApp();
    _initCurrency();
  }

  Future<void> _initializeApp() async {
    try {
      _backupManager ??= BackupRestoreManager.instance;
      // Ensure backup manager is ready
      await _backupManager!.refreshBackupHistory();
      hasInitialized.value = true;
    } catch (_) {
      CommonUtils.printLog('Home initialization failed.');
    }
  }

  Future<void> refreshBackupStatus() async {
    _backupManager ??= BackupRestoreManager.instance;
    await _backupManager!.refreshBackupHistory();
    update(); // Notify listeners of any changes
  }

  void _initCurrency() {
    selectedCurrency.value = _storageManager.getCurrency();
  }

  /// Update currency
  void updateCurrency(Currency currency) {
    selectedCurrency.value = currency;
    _storageManager.setCurrency(currency);
  }

  @override
  void onAppRefresh() {
    super.onAppRefresh();
    // Refresh all data after backup restoration
    _initCurrency();
    _initializeApp();
    update(); // Notify all listeners
  }
}
